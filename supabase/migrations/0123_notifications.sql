-- Studio-Masons ERP — notifications: a bell in the ERP and pop-ups on devices.
-- Run AFTER 0122_gst_and_remarks_on_pos.sql.
--
-- WHO HEARS WHAT (owner, 24 Dec 2026)
--   * An item reaches your approval stage       -> the people who hold the stage
--   * Your request is approved or refused        -> the person who raised it
--   * A task is given to you, or a question asked -> you / the role being asked
--   * A PO is released                           -> who asked for the items, and who
--                                                   can receive goods on the project
--   * Goods are received                         -> the PO's buyer and who asked for them
--   * Approvals still waiting                    -> each approver, 09:00 every morning
--   Nobody is told about something they just did themselves.
--
-- HOW A POP-UP LEAVES
--   A new row makes the database call the website's /api/push/send, which claims
--   the unsent rows and sends them. push_settings holds the keys and the address;
--   the website fills it in the first time someone turns pop-ups on.

-- ── 1. Tables ────────────────────────────────────────────────────────────────
create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles (id) on delete cascade,
  kind       text not null check (kind in ('approval', 'result', 'task', 'question', 'order', 'reminder')),
  title      text not null,
  body       text,
  href       text not null check (href like '/%' and href not like '//%'),
  -- What it is about, so it can be cleared once that is settled.
  about      text,
  -- The event, so one event never notifies the same person twice.
  key        text not null,
  created_at timestamptz not null default now(),
  read_at    timestamptz,
  pushed_at  timestamptz,
  unique (user_id, key)
);
create index if not exists notifications_user_idx on public.notifications (user_id, created_at desc);
create index if not exists notifications_about_idx on public.notifications (about) where read_at is null;
create index if not exists notifications_unpushed_idx on public.notifications (created_at) where pushed_at is null;
alter table public.notifications enable row level security;
drop policy if exists "notifications_select" on public.notifications;
create policy "notifications_select" on public.notifications for select using (user_id = auth.uid());
revoke insert, update, delete on public.notifications from anon, authenticated;

-- One row per browser with pop-ups on. The website sends to these addresses, so
-- only the browser makers' own push services are accepted.
create table if not exists public.push_subscriptions (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles (id) on delete cascade,
  endpoint   text not null unique check (
    length(endpoint) < 2000 and
    endpoint ~ '^https://(fcm\.googleapis\.com|([a-z0-9-]+\.)*push\.services\.mozilla\.com|([a-z0-9-]+\.)*notify\.windows\.com|([a-z0-9-]+\.)*push\.apple\.com)/'),
  p256dh     text not null,
  auth       text not null,
  created_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx on public.push_subscriptions (user_id);
alter table public.push_subscriptions enable row level security;
revoke insert, update, delete on public.push_subscriptions from anon, authenticated;

-- No policies: only the service key and the functions below read it.
create table if not exists public.push_settings (
  only_row    boolean primary key default true check (only_row),
  public_key  text not null,
  private_key text not null,
  site_url    text not null,
  secret      text not null
);
alter table public.push_settings enable row level security;
revoke insert, update, delete on public.push_settings from anon, authenticated;

-- ── 2. Writing one ───────────────────────────────────────────────────────────
create or replace function public.notify_people(
  p_users uuid[], p_kind text, p_title text, p_body text, p_href text, p_about text, p_key text
)
returns void
language sql security definer set search_path = public
as $$
  insert into public.notifications (user_id, kind, title, body, href, about, key, pushed_at)
  select p.id, p_kind, left(p_title, 160), nullif(left(p_body, 240), ''), p_href, p_about, p_key,
         case
           -- Data loaded with the service key (the demo) fills the bell quietly.
           when auth.role() = 'service_role' then now()
           -- A PO edited line by line restarts its approval each time: one pop-up is enough.
           when p_kind = 'approval' and exists (
             select 1 from public.notifications n
             where n.user_id = p.id and n.kind = 'approval' and n.about = p_about
               and n.created_at > now() - interval '10 minutes') then now()
         end
  from public.profiles p
  where p.id = any (p_users) and p.deactivated_at is null and p.id is distinct from auth.uid()
  on conflict (user_id, key) do nothing;
$$;
revoke execute on function public.notify_people(uuid[], text, text, text, text, text, text) from public, anon, authenticated;

-- Everyone who holds a role, on a project when it is a project role. The same
-- rule as holds_role (0092), for all people instead of the caller.
create or replace function public.role_people(p_role uuid, p_project uuid)
returns uuid[]
language sql stable security definer set search_path = public
as $$
  select coalesce(array_agg(distinct x.user_id), '{}') from (
    select p.id as user_id from public.profiles p
    where p.role_id = p_role and (select r.department_id from public.roles r where r.id = p_role) is null
    union
    select m.user_id from public.project_members m
    where m.role_id = p_role and m.project_id = p_project
    union
    select tm.user_id from public.team_members tm
    where tm.all_projects and tm.all_projects_role_id = p_role and p_project is not null) x;
$$;
revoke execute on function public.role_people(uuid, uuid) from public, anon, authenticated;

-- Who can give the stage a request waits on: approval_stage_block (0092) for
-- everyone. Administrators who could only step in are not included.
create or replace function public.approval_stage_people(p_request uuid)
returns uuid[]
language sql stable security definer set search_path = public
as $$
  select coalesce(array_agg(distinct u.id), '{}')
  from public.approval_requests a
  cross join lateral (select a.stages -> a.current as s) st
  cross join lateral (
    select dl.user_id as id from public.department_leads dl
    where st.s ->> 'approver' = 'dept_lead'
      and (dl.department_id in (select tm.department_id from public.team_members tm where tm.user_id = a.requester)
           or dl.department_id = (select pr.department_id from public.projects pr where pr.id = a.project_id))
    union
    select unnest(public.role_people(nullif(st.s ->> 'role_id', '')::uuid, a.project_id))
    where st.s ->> 'approver' is distinct from 'dept_lead') u
  where a.id = p_request and a.status = 'pending'
    and not (coalesce((st.s ->> 'block_own')::boolean, true) and u.id is not distinct from a.requester)
    and not exists (select 1 from public.approval_decisions d where d.request_id = a.id and d.decided_by = u.id);
$$;
revoke execute on function public.approval_stage_people(uuid) from public, anon, authenticated;

-- "Purchase order · PO-012", for a title.
create or replace function public.approval_title(p_flow text, p_item uuid)
returns text
language sql stable security definer set search_path = public
as $$
  select concat_ws(' · ', (select f.label from public.approval_flows f where f.id = p_flow),
    case
      when p_flow in ('order', 'advance') then (select o.po_number from public.procurement_orders o where o.id = p_item)
      when p_flow = 'vendor' then (select v.name from public.procurement_vendors v where v.id = p_item)
      when p_flow = 'invoice' then (select i.invoice_no from public.finance_invoices i where i.id = p_item)
      when p_flow = 'payment' then (select i.invoice_no from public.finance_payment_requests q
                                    join public.finance_invoices i on i.id = q.invoice_id where q.id = p_item)
      when p_flow = 'retention_early' then (select i.invoice_no from public.finance_retention r
                                            join public.finance_invoices i on i.id = r.invoice_id where r.id = p_item)
      when p_flow = 'budget' then (select 'Version ' || b.version_no from public.procurement_budgets b where b.id = p_item)
      when p_flow = 'pettycash' then (select e.description from public.pettycash_entries e where e.id = p_item)
      when p_flow = 'change_order' then (select c.title from public.project_change_requests c where c.id = p_item)
    end);
$$;
revoke execute on function public.approval_title(text, uuid) from public, anon, authenticated;

-- ── 3. Approvals ─────────────────────────────────────────────────────────────
-- Runs when the whole save is finished, not on each step of it: a new PO's
-- approval is restarted for every line, and only the last one stands.
-- A failure here must never undo the approval itself, so it is only logged.
create or replace function public.notify_approval()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_flow  text := case when tg_op = 'DELETE' then old.flow_id else new.flow_id end;
  v_item  uuid := case when tg_op = 'DELETE' then old.item_id else new.item_id end;
  v_about text := v_flow || ':' || v_item;
  r       public.approval_requests;
  d       public.approval_decisions;
  v_p     text;
begin
  select * into r from public.approval_requests where flow_id = v_flow and item_id = v_item;
  -- Settled, or moved to another stage: the earlier "needs you" is done with.
  update public.notifications set read_at = now()
   where about = v_about and kind = 'approval' and read_at is null
     and (r.id is null or r.status <> 'pending' or key <> 'approval:' || r.id || ':' || r.current);

  if tg_op <> 'DELETE' and r.status = 'pending' then
    select coalesce(pr.name, '') into v_p from public.projects pr where pr.id = r.project_id;
    perform public.notify_people(
      public.approval_stage_people(r.id), 'approval',
      'Needs your approval: ' || public.approval_title(v_flow, v_item),
      concat_ws(' · ', nullif(v_p, ''),
        'from ' || (select coalesce(p.full_name, p.email) from public.profiles p where p.id = r.requester)),
      '/approvals', v_about, 'approval:' || r.id || ':' || r.current);
  end if;

  if tg_op = 'UPDATE' and old.status = 'pending' and new.status in ('approved', 'rejected') then
    -- Only a real decision: undoing an amendment also marks its request approved.
    select * into d from public.approval_decisions x
     where x.request_id = new.id and x.stage_index = new.current and x.decision = new.status
     order by x.decided_at desc limit 1;
    if d.id is not null then
      perform public.notify_people(
        array[new.requester], 'result',
        case new.status when 'approved' then 'Approved: ' else 'Refused: ' end || public.approval_title(v_flow, v_item),
        concat_ws(': ', 'By ' || (select coalesce(p.full_name, p.email) from public.profiles p where p.id = d.decided_by), d.note),
        case
          when v_flow = 'pettycash' then '/pettycash'
          when v_flow = 'vendor' then '/procurement/vendors'
          when new.project_id is null then '/projects'
          else '/projects/' || new.project_id || case
            when v_flow = 'order' then '/orders/' || v_item
            when v_flow = 'intent' then '/intents'
            when v_flow = 'budget' then '/budget'
            when v_flow in ('brief', 'brief_revision') then '/brief/' || v_item
            when v_flow in ('invoice', 'payment', 'advance', 'retention_early') then '/finance'
            else '' end
        end,
        v_about, 'result:' || new.id);
    end if;
  end if;
  return null;
exception when others then
  raise warning 'notify_approval: %', sqlerrm;
  return null;
end;
$$;
revoke execute on function public.notify_approval() from public, anon, authenticated;
drop trigger if exists approval_requests_notify on public.approval_requests;
create constraint trigger approval_requests_notify
  after insert or update or delete on public.approval_requests
  deferrable initially deferred
  for each row execute function public.notify_approval();

-- ── 4. Tasks ─────────────────────────────────────────────────────────────────
create or replace function public.notify_task()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare v_dept text; v_user uuid; t public.tasks;
begin
  if tg_table_name = 'task_invites' then
    v_user := new.user_id;
    select * into t from public.tasks where id = new.task_id;
  else
    if tg_op = 'UPDATE' and new.assignee_id is not distinct from old.assignee_id then return null; end if;
    v_user := new.assignee_id; t := new;
  end if;
  if v_user is null or t.status = 'done' then return null; end if;
  select d.key into v_dept from public.departments d where d.id = t.department_id;
  perform public.notify_people(
    array[v_user], 'task',
    case when tg_table_name = 'task_invites' then 'Added to a task: ' else 'Task for you: ' end || t.title,
    concat_ws(' · ', (select pr.name from public.projects pr where pr.id = t.project_id),
              'due ' || to_char(t.due_date, 'DD/MM/YYYY')),
    case when v_dept = 'design' then '/design/tasks' else '/departments/' || t.department_id || '/tasks' end,
    'task:' || t.id, 'task:' || t.id || ':' || gen_random_uuid());
  return null;
exception when others then
  raise warning 'notify_task: %', sqlerrm;
  return null;
end;
$$;
revoke execute on function public.notify_task() from public, anon, authenticated;
drop trigger if exists tasks_notify on public.tasks;
create trigger tasks_notify after insert or update of assignee_id on public.tasks
  for each row execute function public.notify_task();
drop trigger if exists task_invites_notify on public.task_invites;
create trigger task_invites_notify after insert on public.task_invites
  for each row execute function public.notify_task();

-- ── 5. Questions between departments (RFIs) ──────────────────────────────────
-- Who a question is with: the role it has reached on that project, or the asked
-- department's leads when nobody holds that role.
create or replace function public.rfi_people(p_rfi uuid)
returns uuid[]
language sql stable security definer set search_path = public
as $$
  select case when cardinality(x.held) > 0 then x.held else
           array(select dl.user_id from public.department_leads dl where dl.department_id = x.dept) end
  from (select public.role_people(q.current_role_id, q.project_id) as held, q.to_department_id as dept
        from public.rfis q where q.id = p_rfi) x;
$$;
revoke execute on function public.rfi_people(uuid) from public, anon, authenticated;

create or replace function public.notify_question()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare q public.rfis; v_users uuid[]; v_title text; v_body text; v_key text;
begin
  if tg_table_name = 'rfis' then
    q := new;
    v_users := public.rfi_people(q.id);
    v_title := case when tg_op = 'INSERT' then 'Question for you: ' else 'Question passed up to you: ' end || q.subject;
    v_key := 'rfi:' || q.id || ':' || q.escalation_level;
  else
    select * into q from public.rfis where id = new.rfi_id;
    -- The opening message comes with the question itself.
    if new.author_id = q.raised_by and not exists (
      select 1 from public.rfi_messages m where m.rfi_id = q.id and m.id <> new.id) then return null; end if;
    v_users := array[q.raised_by] || array(select m.author_id from public.rfi_messages m where m.rfi_id = q.id);
    if new.author_id = q.raised_by and not exists (
      select 1 from public.rfi_messages m where m.rfi_id = q.id and m.author_id <> q.raised_by) then
      v_users := public.rfi_people(q.id);
    end if;
    v_users := array_remove(v_users, new.author_id);
    v_title := case when new.is_answer then 'Answered: ' else 'New message: ' end || q.subject;
    v_body := left(new.body, 140);
    v_key := 'rfi-msg:' || new.id;
  end if;
  perform public.notify_people(
    v_users, 'question', v_title,
    concat_ws(' · ', (select pr.name from public.projects pr where pr.id = q.project_id), v_body),
    '/projects/' || q.project_id, 'rfi:' || q.id, v_key);
  return null;
exception when others then
  raise warning 'notify_question: %', sqlerrm;
  return null;
end;
$$;
revoke execute on function public.notify_question() from public, anon, authenticated;
drop trigger if exists rfis_notify on public.rfis;
create trigger rfis_notify after insert or update of escalation_level on public.rfis
  for each row execute function public.notify_question();
drop trigger if exists rfi_messages_notify on public.rfi_messages;
create trigger rfi_messages_notify after insert on public.rfi_messages
  for each row execute function public.notify_question();

-- ── 6. POs released, goods received ──────────────────────────────────────────
create or replace function public.notify_order()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare o public.procurement_orders; v_users uuid[]; v_title text; v_key text;
begin
  if tg_table_name = 'procurement_orders' then
    -- Undoing an amendment also goes back to "issued", with its old date.
    if new.status <> 'issued' or old.status not in ('draft', 'amending')
       or new.issued_at is not distinct from old.issued_at then return null; end if;
    o := new;
    v_title := o.po_number || case when old.status = 'amending' then ' changed and released' else ' released' end;
    v_key := 'released:' || o.id || ':' || o.version_no;
    v_users := array(
      select m.user_id from public.project_members m
      join public.role_permissions rp on rp.role_id = m.role_id
      where m.project_id = o.project_id and rp.resource = 'procurement.receipt' and rp.action = 'create'
      union
      select tm.user_id from public.team_members tm
      join public.role_permissions rp on rp.role_id = tm.all_projects_role_id
      where tm.all_projects and rp.resource = 'procurement.receipt' and rp.action = 'create');
  else
    select * into o from public.procurement_orders where id = new.order_id;
    v_title := 'Goods received: ' || o.po_number;
    v_key := 'received:' || new.id;
    v_users := array[o.prepared_by, o.issued_by];
  end if;
  v_users := v_users || (select i.raised_by from public.procurement_intents i where i.id = o.intent_id);
  perform public.notify_people(
    v_users, 'order', v_title,
    concat_ws(' · ', (select v.name from public.procurement_vendors v where v.id = o.vendor_id),
                     (select pr.name from public.projects pr where pr.id = o.project_id)),
    '/projects/' || o.project_id || '/orders/' || o.id, 'order-news:' || o.id, v_key);
  return null;
exception when others then
  raise warning 'notify_order: %', sqlerrm;
  return null;
end;
$$;
revoke execute on function public.notify_order() from public, anon, authenticated;
drop trigger if exists procurement_orders_notify on public.procurement_orders;
create trigger procurement_orders_notify after update of status on public.procurement_orders
  for each row execute function public.notify_order();
drop trigger if exists procurement_receipts_notify on public.procurement_receipts;
create trigger procurement_receipts_notify after insert on public.procurement_receipts
  for each row execute function public.notify_order();

-- ── 7. The morning reminder ──────────────────────────────────────────────────
create or replace function public.remind_waiting_approvals()
returns void
language plpgsql security definer set search_path = public
as $$
declare w record; v_day text := to_char(now() at time zone 'Asia/Kolkata', 'YYYY-MM-DD');
begin
  -- Yesterday's reminder is replaced by today's; old news goes after 90 days.
  delete from public.notifications where kind = 'reminder' and key <> 'reminder:' || v_day;
  delete from public.notifications where created_at < now() - interval '90 days';
  for w in
    select u.id, count(*) as n,
           string_agg(public.approval_title(a.flow_id, a.item_id), ', ' order by a.created_at) as items
    from public.approval_requests a
    cross join lateral unnest(public.approval_stage_people(a.id)) as u(id)
    where a.status = 'pending'
    group by u.id
  loop
    perform public.notify_people(
      array[w.id], 'reminder',
      case when w.n = 1 then '1 approval is waiting for you' else w.n || ' approvals are waiting for you' end,
      w.items, '/approvals', 'reminder', 'reminder:' || v_day);
  end loop;
end;
$$;
revoke execute on function public.remind_waiting_approvals() from public, anon, authenticated;
grant execute on function public.remind_waiting_approvals() to service_role;

-- 03:30 UTC = 09:00 in India.
select cron.schedule('erp-approval-reminder', '30 3 * * *', 'select public.remind_waiting_approvals()');

-- ── 8. Sending pop-ups ───────────────────────────────────────────────────────
create or replace function public.push_new_notifications()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare s public.push_settings;
begin
  if exists (select 1 from new_rows n join public.push_subscriptions p on p.user_id = n.user_id
             where n.pushed_at is null) then
    select * into s from public.push_settings where only_row;
    if found then
      perform net.http_post(
        url     := s.site_url || '/api/push/send',
        headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || s.secret),
        body    := '{}'::jsonb);
    end if;
  end if;
  return null;
exception when others then
  raise warning 'push_new_notifications: %', sqlerrm;
  return null;
end;
$$;
revoke execute on function public.push_new_notifications() from public, anon, authenticated;
drop trigger if exists notifications_push on public.notifications;
create trigger notifications_push after insert on public.notifications
  referencing new table as new_rows
  for each statement execute function public.push_new_notifications();

-- The website takes what is unsent, so two calls at once never send one twice.
-- Anything older than an hour is stale and stays in the bell only.
create or replace function public.claim_push_batch()
returns table (subscription_id uuid, endpoint text, p256dh text, auth text,
               notification_id uuid, title text, body text, about text)
language sql security definer set search_path = public
as $$
  with claimed as (
    update public.notifications n set pushed_at = now()
    where n.pushed_at is null and n.read_at is null and n.created_at > now() - interval '1 hour'
    returning n.id, n.user_id, n.title, n.body, n.about)
  select s.id, s.endpoint, s.p256dh, s.auth, c.id, c.title, c.body, c.about
  from claimed c join public.push_subscriptions s on s.user_id = c.user_id;
$$;
revoke execute on function public.claim_push_batch() from public, anon, authenticated;
grant execute on function public.claim_push_batch() to service_role;

-- ── 9. What the bell calls ───────────────────────────────────────────────────
create or replace function public.mark_notifications_read()
returns void
language sql security definer set search_path = public
as $$
  update public.notifications set read_at = now() where user_id = auth.uid() and read_at is null;
$$;
revoke execute on function public.mark_notifications_read() from public, anon;
grant execute on function public.mark_notifications_read() to authenticated;

-- Marks one read and says where it leads; nothing when it isn't the caller's.
create or replace function public.open_notification(p_id uuid)
returns text
language sql security definer set search_path = public
as $$
  update public.notifications set read_at = coalesce(read_at, now())
  where id = p_id and user_id = auth.uid()
  returning href;
$$;
revoke execute on function public.open_notification(uuid) from public, anon;
grant execute on function public.open_notification(uuid) to authenticated;

-- A shared computer's pop-ups follow whoever turned them on last.
create or replace function public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update
    set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
end;
$$;
revoke execute on function public.save_push_subscription(text, text, text) from public, anon;
grant execute on function public.save_push_subscription(text, text, text) to authenticated;

create or replace function public.remove_push_subscription(p_endpoint text)
returns void
language sql security definer set search_path = public
as $$
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid();
$$;
revoke execute on function public.remove_push_subscription(text) from public, anon;
grant execute on function public.remove_push_subscription(text) to authenticated;

-- ── 10. The bell updates by itself ───────────────────────────────────────────
do $$
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'notifications') then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;
