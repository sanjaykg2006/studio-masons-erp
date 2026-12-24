-- Studio-Masons ERP — GST on purchase orders, and remarks.
-- Run AFTER 0121_po_counter_names_its_row.sql.
--
-- THE RULES (owner, 24 Dec 2026)
--   * Each PO item has its own GST rate, entered when the PO is raised.
--   * The buyer chooses the billing branch then too; Finance can still change it.
--     Vendor and branch in the same state (the first two digits of the GSTINs):
--     CGST + SGST. Different states: IGST.
--   * Procurement writes remarks on a PO; everyone who can see it reads them.
--   * PO amounts elsewhere (approvals, budget, the PO document) stay before GST.
--     Changing an item's GST rate sends the PO back for approval, like its price.

-- ── 1. The rate on each item ─────────────────────────────────────────────────
alter table public.procurement_order_lines
  add column if not exists gst_pct numeric not null default 18 check (gst_pct >= 0 and gst_pct <= 100);

-- A PO's tax. Each line is rounded to paise, as on a bill. kind is null when the
-- branch or a GSTIN is missing: the tax is known, but not how it splits.
-- Mirrored for the screens in src/modules/procurement/po-gst.ts.
create or replace function public.order_gst(p_order uuid)
returns table (base numeric, cgst numeric, sgst numeric, igst numeric, tax numeric, kind text)
language sql stable security definer set search_path = public
as $$
  with k as (
    select case
             when v.gst !~ '^[0-9]{2}' or bb.gstin !~ '^[0-9]{2}' or v.gst is null or bb.gstin is null then null
             when left(v.gst, 2) = left(bb.gstin, 2) then 'intra' else 'inter' end as kind
    from public.procurement_orders o
    join public.procurement_vendors v on v.id = o.vendor_id
    left join public.billing_branches bb on bb.id = o.billing_branch_id
    where o.id = p_order),
  l as (
    select coalesce(sum(ol.amount), 0) as base,
           coalesce(sum(round(ol.amount * ol.gst_pct / 200, 2)), 0) as half,
           coalesce(sum(round(ol.amount * ol.gst_pct / 100, 2)), 0) as whole
    from public.procurement_order_lines ol where ol.order_id = p_order)
  select l.base,
         case when k.kind = 'intra' then l.half else 0 end,
         case when k.kind = 'intra' then l.half else 0 end,
         case when k.kind = 'inter' then l.whole else 0 end,
         case when k.kind = 'intra' then l.half * 2 else l.whole end,
         k.kind
  from l cross join k;
$$;
revoke execute on function public.order_gst(uuid) from public, anon, authenticated;

drop function if exists public.get_order_lines(uuid);
create function public.get_order_lines(p_order uuid)
returns table (
  id uuid, description text, unit text, location text,
  qty_ordered numeric, rate numeric, amount numeric,
  budget_rate numeric, qty_received numeric, gst_pct numeric
)
language sql stable security definer set search_path = public
as $$
  select ol.id, ol.description, ol.unit, ol.location,
         ol.qty_ordered, ol.rate, ol.amount, ol.budget_rate,
         coalesce((
           select sum(rl.qty_received) from public.procurement_receipt_lines rl
           where rl.order_line_id = ol.id
         ), 0),
         ol.gst_pct
  from public.procurement_order_lines ol
  join public.procurement_orders o on o.id = ol.order_id
  where ol.order_id = p_order
    and public.has_project_permission(o.project_id, 'procurement.order', 'read')
  order by ol.sort;
$$;
revoke execute on function public.get_order_lines(uuid) from public, anon;
grant execute on function public.get_order_lines(uuid) to authenticated;

-- ── 2. Raising, correcting and amending ──────────────────────────────────────
drop function if exists public.create_orders_from_intent(uuid, jsonb, jsonb);
create or replace function public.create_orders_from_intent(
  p_intent uuid, p_lines jsonb, p_vendor_docs jsonb, p_branch uuid
)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  v_project uuid; v_status public.procurement_intent_status;
  v_vendor uuid; v_order uuid; v_seq int; v_made int := 0;
  v_doc text; v_sort int; a jsonb;
  v_line uuid; v_rate numeric; v_open numeric; v_gst numeric;
begin
  select project_id, status into v_project, v_status
  from public.procurement_intents where id = p_intent for update;
  if v_project is null then raise exception 'Intent not found'; end if;
  if not public.has_project_permission(v_project, 'procurement.order', 'issue') then
    raise exception 'Not authorized to raise purchase orders on this project';
  end if;
  if v_status <> 'approved' then raise exception 'The intent must be approved first'; end if;
  if p_lines is null or jsonb_array_length(p_lines) = 0 then
    raise exception 'Assign a vendor and rate to at least one line';
  end if;
  if not exists (select 1 from public.billing_branches where id = p_branch and active) then
    raise exception 'Choose the billing branch';
  end if;

  -- One series for the whole company. The row lock makes two people generating
  -- at once take turns, on any projects.
  insert into public.procurement_po_counter default values on conflict do nothing;
  select last_number into v_seq from public.procurement_po_counter where only_row for update;

  -- One PO per distinct vendor named in the lines.
  for v_vendor in
    select distinct (value->>'vendor_id')::uuid from jsonb_array_elements(p_lines)
  loop
    if v_vendor is null then raise exception 'Every line needs a vendor'; end if;
    if not exists (
      select 1 from public.procurement_vendors
      where id = v_vendor and status = 'approved'
    ) then
      raise exception 'A chosen vendor is not an approved vendor in the directory';
    end if;

    -- Its supporting document is required.
    select nullif(trim(vd.value->>'support_file'), '') into v_doc
    from jsonb_array_elements(coalesce(p_vendor_docs, '[]'::jsonb)) vd
    where (vd.value->>'vendor_id')::uuid = v_vendor
    limit 1;
    if v_doc is null then
      raise exception 'Attach a supporting document for every vendor before generating';
    end if;

    insert into public.procurement_orders (project_id, intent_id, vendor_id, po_number, support_file, billing_branch_id)
    values (v_project, p_intent, v_vendor, public.po_number_text(v_seq + 1), v_doc, p_branch)
    returning id into v_order;

    v_sort := 0;
    for a in
      select value from jsonb_array_elements(p_lines)
      where (value->>'vendor_id')::uuid = v_vendor
    loop
      v_line := (a->>'intent_line_id')::uuid;
      v_rate := coalesce((a->>'rate')::numeric, 0);
      if v_rate < 0 then raise exception 'A vendor rate cannot be negative'; end if;
      v_gst := (a->>'gst_pct')::numeric;
      if v_gst is null or v_gst < 0 or v_gst > 100 then
        raise exception 'Enter a GST rate from 0 to 100 on every line';
      end if;

      -- The line must belong to THIS intent, and still have an open quantity.
      if not exists (
        select 1 from public.procurement_intent_lines
        where id = v_line and intent_id = p_intent
      ) then
        raise exception 'A line does not belong to this intent';
      end if;
      v_open := public.intent_line_open_qty(v_line);
      if v_open <= 0 then continue; end if;

      insert into public.procurement_order_lines
        (order_id, budget_line_id, intent_line_id, description, unit, location,
         qty_ordered, rate, gst_pct, budget_rate, sort)
      select v_order, il.budget_line_id, il.id, bl.description, bl.unit, il.location,
             v_open, v_rate, v_gst, bl.rate, v_sort
      from public.procurement_intent_lines il
      join public.procurement_budget_lines bl on bl.id = il.budget_line_id
      where il.id = v_line;

      v_sort := v_sort + 1;
    end loop;

    -- A vendor whose lines were all already covered leaves an empty PO — drop it.
    if not exists (select 1 from public.procurement_order_lines where order_id = v_order) then
      delete from public.procurement_orders where id = v_order;
    else
      -- Taken only now, so a dropped PO leaves no gap.
      v_seq := v_seq + 1;
      update public.procurement_po_counter set last_number = v_seq where only_row;
      v_made := v_made + 1;
    end if;
  end loop;

  if v_made = 0 then raise exception 'Nothing to order — these lines are already covered'; end if;
  return v_made;
end;
$$;
revoke execute on function public.create_orders_from_intent(uuid, jsonb, jsonb, uuid) from public, anon;
grant execute on function public.create_orders_from_intent(uuid, jsonb, jsonb, uuid) to authenticated;

-- A wrong rate can be put right while the PO is a draft or being amended.
create or replace function public.set_order_line_gst(p_line uuid, p_gst_pct numeric)
returns void
language plpgsql security definer set search_path = public
as $$
declare v_project uuid; v_status public.procurement_order_status;
begin
  select o.project_id, o.status into v_project, v_status
  from public.procurement_order_lines ol
  join public.procurement_orders o on o.id = ol.order_id
  where ol.id = p_line;
  if v_project is null then raise exception 'Line not found'; end if;
  if not public.has_project_permission(v_project, 'procurement.order', 'update') then
    raise exception 'Not authorized to change this PO';
  end if;
  if v_status not in ('draft', 'amending') then raise exception 'Open an amendment first'; end if;
  if p_gst_pct is null or p_gst_pct < 0 or p_gst_pct > 100 then
    raise exception 'Enter a GST rate from 0 to 100';
  end if;
  update public.procurement_order_lines set gst_pct = p_gst_pct where id = p_line;
end;
$$;
revoke execute on function public.set_order_line_gst(uuid, numeric) from public, anon;
grant execute on function public.set_order_line_gst(uuid, numeric) to authenticated;

-- Unchanged but for GST: it counts as a change, and an undone amendment restores it.
create or replace function public.order_lines_restart_approval()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_order   uuid := case when tg_op = 'DELETE' then old.order_id else new.order_id end;
  v_project uuid; v_status public.procurement_order_status;
begin
  if tg_op = 'UPDATE'
     and new.qty_ordered is not distinct from old.qty_ordered
     and new.rate is not distinct from old.rate
     and new.gst_pct is not distinct from old.gst_pct then
    return null;
  end if;

  select project_id, status into v_project, v_status
  from public.procurement_orders where id = v_order for update;
  -- Gone (the lines are being deleted with their order), or live: nothing to do.
  if v_project is null or v_status not in ('draft', 'amending') then return null; end if;

  update public.procurement_orders
     set finance_reviewed_by = null, finance_reviewed_at = null,
         director_approved_by = null, director_approved_at = null,
         senior_bypass_by = null, senior_bypass_at = null
   where id = v_order
     and (finance_reviewed_by is not null or director_approved_by is not null
          or senior_bypass_by is not null);

  delete from public.approval_requests where flow_id = 'order' and item_id = v_order;
  perform public.approval_start('order', v_order, auth.uid(), v_project,
                                public.order_total_value(v_order));
  return null;
end;
$$;

create or replace function public.start_amendment(p_order uuid, p_note text)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_project uuid;
  v_status  public.procurement_order_status;
  v_ver     int;
  v_snap    jsonb;
  o         public.procurement_orders%rowtype;
begin
  select * into o from public.procurement_orders where id = p_order;
  if o.id is null then raise exception 'Order not found'; end if;
  v_project := o.project_id; v_status := o.status; v_ver := o.version_no;

  if not public.has_project_permission(v_project, 'procurement.order', 'update') then
    raise exception 'Not authorized to amend this PO';
  end if;
  if v_status <> 'issued' then raise exception 'Only a live (issued) PO can be amended'; end if;

  -- Snapshot BY LINE ID as well as description, so cancelling restores the
  -- exact rows rather than guessing from text that may itself have changed.
  select jsonb_agg(jsonb_build_object(
           'id', ol.id, 'description', ol.description,
           'qty_ordered', ol.qty_ordered, 'rate', ol.rate, 'gst_pct', ol.gst_pct))
    into v_snap
  from public.procurement_order_lines ol where ol.order_id = p_order;

  insert into public.procurement_order_amendments (
    order_id, version_no, note, lines_snapshot,
    prev_finance_reviewed_by, prev_finance_reviewed_at,
    prev_director_approved_by, prev_director_approved_at,
    prev_senior_bypass_by, prev_senior_bypass_at
  )
  values (
    p_order, v_ver, nullif(trim(p_note), ''), v_snap,
    o.finance_reviewed_by, o.finance_reviewed_at,
    o.director_approved_by, o.director_approved_at,
    o.senior_bypass_by, o.senior_bypass_at
  );

  update public.procurement_orders
     set status = 'amending', version_no = version_no + 1,
         finance_reviewed_by = null, finance_reviewed_at = null,
         director_approved_by = null, director_approved_at = null,
         senior_bypass_by = null, senior_bypass_at = null
   where id = p_order;
end;
$$;

create or replace function public.cancel_amendment(p_order uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_project uuid;
  v_status  public.procurement_order_status;
  v_amend   public.procurement_order_amendments%rowtype;
  a         jsonb;
begin
  select project_id, status into v_project, v_status
  from public.procurement_orders where id = p_order;
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'procurement.order', 'update') then
    raise exception 'Not authorized to amend this PO';
  end if;
  if v_status <> 'amending' then
    raise exception 'This PO is not being amended';
  end if;

  select * into v_amend
  from public.procurement_order_amendments
  where order_id = p_order and cancelled_at is null
  order by created_at desc limit 1;
  if v_amend.id is null then
    raise exception 'No open amendment to cancel';
  end if;

  -- Undo any line edits made during the amendment.
  if v_amend.lines_snapshot is not null then
    for a in select value from jsonb_array_elements(v_amend.lines_snapshot) loop
      -- Rows written before this migration have no 'id'; skip rather than
      -- guess, so a cancel never rewrites the wrong line.
      if (a->>'id') is not null then
        update public.procurement_order_lines
           set qty_ordered = coalesce((a->>'qty_ordered')::numeric, qty_ordered),
               rate        = coalesce((a->>'rate')::numeric, rate),
               gst_pct     = coalesce((a->>'gst_pct')::numeric, gst_pct)
         where id = (a->>'id')::uuid and order_id = p_order;
      end if;
    end loop;
  end if;

  -- Restore the sign-offs the amendment cleared and go back to live.
  update public.procurement_orders
     set status = 'issued',
         version_no = greatest(1, version_no - 1),
         finance_reviewed_by  = v_amend.prev_finance_reviewed_by,
         finance_reviewed_at  = v_amend.prev_finance_reviewed_at,
         director_approved_by = v_amend.prev_director_approved_by,
         director_approved_at = v_amend.prev_director_approved_at,
         senior_bypass_by     = v_amend.prev_senior_bypass_by,
         senior_bypass_at     = v_amend.prev_senior_bypass_at
   where id = p_order;

  -- Kept, not deleted: the trail should show that an amendment was opened and
  -- withdrawn, rather than pretending it never happened.
  update public.procurement_order_amendments
     set cancelled_at = now()
   where id = v_amend.id;

  -- The PO stands on its original sign-offs again. Close the amendment's request:
  -- left pending it kept showing under Waiting approvals, and the next amendment
  -- would have carried on from it, sign-offs included.
  update public.approval_requests set status = 'approved'
   where flow_id = 'order' and item_id = p_order and status <> 'approved';

  perform public.recompute_order_over_budget(p_order);
end;
$$;

-- ── 3. Remarks ───────────────────────────────────────────────────────────────
create table if not exists public.procurement_order_remarks (
  id         uuid primary key default gen_random_uuid(),
  order_id   uuid not null references public.procurement_orders (id) on delete cascade,
  body       text not null check (length(trim(body)) between 1 and 2000),
  created_by uuid references public.profiles (id) on delete set null default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists procurement_order_remarks_order_idx
  on public.procurement_order_remarks (order_id, created_at desc);
alter table public.procurement_order_remarks enable row level security;
drop policy if exists "procurement_order_remarks_select" on public.procurement_order_remarks;
create policy "procurement_order_remarks_select" on public.procurement_order_remarks
  for select using (public.can_order(order_id, 'read'));
revoke insert, update, delete on public.procurement_order_remarks from anon, authenticated;

-- Procurement's own people (its team and its lead), and full-access administrators.
create or replace function public.can_write_order_remarks()
returns boolean
language sql stable security definer set search_path = public
as $$
  select auth.uid() is not null and (
    public.has_full_access()
    or exists (select 1 from public.team_members tm join public.departments d on d.id = tm.department_id
               where tm.user_id = auth.uid() and d.key = 'procurement')
    or exists (select 1 from public.department_leads dl join public.departments d on d.id = dl.department_id
               where dl.user_id = auth.uid() and d.key = 'procurement'));
$$;
revoke execute on function public.can_write_order_remarks() from public, anon;
grant execute on function public.can_write_order_remarks() to authenticated;

-- Add-only: a remark stands as written, under its writer's name.
create or replace function public.add_order_remark(p_order uuid, p_body text)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.can_order(p_order, 'read') or not public.can_write_order_remarks() then
    raise exception 'Only Procurement can write remarks on a PO';
  end if;
  if nullif(trim(p_body), '') is null then raise exception 'Write a remark'; end if;
  if length(trim(p_body)) > 2000 then raise exception 'Keep a remark under 2,000 characters'; end if;
  insert into public.procurement_order_remarks (order_id, body, created_by)
  values (p_order, trim(p_body), auth.uid());
end;
$$;
revoke execute on function public.add_order_remark(uuid, text) from public, anon;
grant execute on function public.add_order_remark(uuid, text) to authenticated;

create or replace function public.list_order_remarks(p_order uuid)
returns table (id uuid, body text, created_at timestamptz, created_name text)
language sql stable security definer set search_path = public
as $$
  select r.id, r.body, r.created_at, coalesce(p.full_name, p.email)
  from public.procurement_order_remarks r
  left join public.profiles p on p.id = r.created_by
  where r.order_id = p_order and public.can_order(p_order, 'read')
  order by r.created_at desc;
$$;
revoke execute on function public.list_order_remarks(uuid) from public, anon;
grant execute on function public.list_order_remarks(uuid) to authenticated;

-- ── 4. The tracker, with the tax and the latest remark ───────────────────────
drop function if exists public.list_po_tracker();
create function public.list_po_tracker()
returns table (
  id uuid, po_number text, version_no integer, status public.procurement_order_status,
  project_id uuid, project_code text, project_name text, vendor_name text,
  raised_at timestamptz, raised_by text, issued_at timestamptz,
  base numeric, cgst numeric, sgst numeric, igst numeric, tax numeric, gst_kind text,
  received numeric, approval_status text, stage_label text,
  last_remark text, remark_count integer
)
language sql stable security definer set search_path = public
as $$
  with mine as materialized (
    select pr.id, pr.code, pr.name from public.projects pr
    where public.has_project_permission(pr.id, 'procurement.order', 'read'))
  select o.id, o.po_number, o.version_no, o.status,
         m.id, m.code, m.name, v.name,
         o.created_at, coalesce(p.full_name, p.email), o.issued_at,
         g.base, g.cgst, g.sgst, g.igst, g.tax, g.kind,
         (select coalesce(sum(rl.qty_received * ol.rate), 0)
            from public.procurement_order_lines ol
            join public.procurement_receipt_lines rl on rl.order_line_id = ol.id
           where ol.order_id = o.id),
         a.status,
         case when a.status = 'pending' then a.stages -> a.current ->> 'label' end,
         (select r.body from public.procurement_order_remarks r where r.order_id = o.id order by r.created_at desc limit 1),
         (select count(*)::int from public.procurement_order_remarks r where r.order_id = o.id)
  from mine m
  join public.procurement_orders o on o.project_id = m.id
  join public.procurement_vendors v on v.id = o.vendor_id
  cross join lateral public.order_gst(o.id) g
  left join public.profiles p on p.id = o.prepared_by
  left join public.approval_requests a on a.flow_id = 'order' and a.item_id = o.id
  order by length(o.po_number) desc, o.po_number desc;
$$;
revoke execute on function public.list_po_tracker() from public, anon;
grant execute on function public.list_po_tracker() to authenticated;
