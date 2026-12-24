-- Studio-Masons ERP — one PO number series for the whole company, and a tracker.
-- Run AFTER 0119_challan_and_po_export.sql.
--
-- WHY
--   Each project numbered its own POs, so every project had a PO-001. The owner
--   wants one running series: PO-001 on one project, PO-002 on the next.
--
-- HOW
--   A counter holds the last number given. A PO takes the next one when it is
--   created and keeps it for good: refused, cancelled or deleted with its project,
--   the number is never given again. Existing POs are renumbered in the order they
--   were raised (live had none when this was written).

-- ── 1. The counter ───────────────────────────────────────────────────────────
create table if not exists public.procurement_po_counter (
  only_row    boolean primary key default true check (only_row),
  last_number integer not null default 0 check (last_number >= 0)
);
comment on table public.procurement_po_counter is
  'The last PO number given, company-wide. Raise it to start the series further on.';
alter table public.procurement_po_counter enable row level security;
-- No policies: only create_orders_from_intent reads or moves it.
revoke insert, update, delete on public.procurement_po_counter from anon, authenticated;

-- PO-001 … PO-999, PO-1000 … (lpad alone would cut the fourth digit off).
create or replace function public.po_number_text(p_number integer)
returns text
language sql immutable set search_path = public
as $$
  select 'PO-' || lpad(p_number::text, greatest(3, length(p_number::text)), '0');
$$;

with numbered as (
  select id, row_number() over (order by created_at, project_id, po_number, id)::int as n
  from public.procurement_orders)
update public.procurement_orders o
   set po_number = public.po_number_text(numbered.n)
  from numbered where numbered.id = o.id;

insert into public.procurement_po_counter (last_number)
select count(*)::int from public.procurement_orders
on conflict (only_row) do update set last_number = excluded.last_number;

create unique index if not exists procurement_orders_po_number_key on public.procurement_orders (po_number);

-- ── 2. Taking the next number ────────────────────────────────────────────────
-- Unchanged from 0114 except for how the number is chosen.
create or replace function public.create_orders_from_intent(
  p_intent uuid, p_lines jsonb, p_vendor_docs jsonb
)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  v_project uuid; v_status public.procurement_intent_status;
  v_vendor uuid; v_order uuid; v_seq int; v_made int := 0;
  v_doc text; v_sort int; a jsonb;
  v_line uuid; v_rate numeric; v_open numeric;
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

  -- One series for the whole company. The row lock makes two people generating
  -- at once take turns, on any projects.
  insert into public.procurement_po_counter default values on conflict do nothing;
  select last_number into v_seq from public.procurement_po_counter for update;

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

    insert into public.procurement_orders (project_id, intent_id, vendor_id, po_number, support_file)
    values (v_project, p_intent, v_vendor, public.po_number_text(v_seq + 1), v_doc)
    returning id into v_order;

    v_sort := 0;
    for a in
      select value from jsonb_array_elements(p_lines)
      where (value->>'vendor_id')::uuid = v_vendor
    loop
      v_line := (a->>'intent_line_id')::uuid;
      v_rate := coalesce((a->>'rate')::numeric, 0);
      if v_rate < 0 then raise exception 'A vendor rate cannot be negative'; end if;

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
         qty_ordered, rate, budget_rate, sort)
      select v_order, il.budget_line_id, il.id, bl.description, bl.unit, il.location,
             v_open, v_rate, bl.rate, v_sort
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
      update public.procurement_po_counter set last_number = v_seq;
      v_made := v_made + 1;
    end if;
  end loop;

  if v_made = 0 then raise exception 'Nothing to order — these lines are already covered'; end if;
  return v_made;
end;
$$;

-- ── 3. The tracker: every PO on the projects the caller may see POs of ───────
create or replace function public.list_po_tracker()
returns table (
  id uuid, po_number text, version_no integer, status public.procurement_order_status,
  project_id uuid, project_code text, project_name text, vendor_name text,
  raised_at timestamptz, raised_by text, issued_at timestamptz,
  total numeric, received numeric, approval_status text, stage_label text
)
language sql stable security definer set search_path = public
as $$
  with mine as materialized (
    select pr.id, pr.code, pr.name from public.projects pr
    where public.has_project_permission(pr.id, 'procurement.order', 'read'))
  select o.id, o.po_number, o.version_no, o.status,
         m.id, m.code, m.name, v.name,
         o.created_at, coalesce(p.full_name, p.email), o.issued_at,
         (select coalesce(sum(ol.amount), 0) from public.procurement_order_lines ol where ol.order_id = o.id),
         (select coalesce(sum(rl.qty_received * ol.rate), 0)
            from public.procurement_order_lines ol
            join public.procurement_receipt_lines rl on rl.order_line_id = ol.id
           where ol.order_id = o.id),
         a.status,
         case when a.status = 'pending' then a.stages -> a.current ->> 'label' end
  from mine m
  join public.procurement_orders o on o.project_id = m.id
  join public.procurement_vendors v on v.id = o.vendor_id
  left join public.profiles p on p.id = o.prepared_by
  left join public.approval_requests a on a.flow_id = 'order' and a.item_id = o.id
  order by length(o.po_number) desc, o.po_number desc;
$$;
revoke execute on function public.list_po_tracker() from public, anon;
grant execute on function public.list_po_tracker() to authenticated;
