-- Studio-Masons ERP — the challan is compulsory on a goods receipt; released POs
-- can be exported for a project.
-- Run AFTER 0118_personal_expenses.sql.
--
--   * Every receipt needs its GRN and the vendor's delivery challan, one of each.
--     Photos stay optional. A receipt recorded before this can have its challan
--     attached later; like the GRN, it can never be replaced.
--   * project_released_orders() is what the Excel export reads.

-- ── 1. The challan ───────────────────────────────────────────────────────────
alter table public.procurement_receipt_files drop constraint if exists procurement_receipt_files_kind_check;
alter table public.procurement_receipt_files
  add constraint procurement_receipt_files_kind_check check (kind in ('grn', 'challan', 'extra'));
create unique index if not exists procurement_receipt_files_one_challan
  on public.procurement_receipt_files (receipt_id) where kind = 'challan';

create or replace function public.procurement_add_receipt_file_row(
  p_receipt uuid, p_order uuid, p_file jsonb
)
returns void
language plpgsql security definer set search_path = public
as $$
declare v_kind text; v_path text; v_name text;
begin
  v_kind := p_file->>'kind';
  v_path := nullif(trim(p_file->>'path'), '');
  v_name := nullif(trim(p_file->>'name'), '');
  if v_kind not in ('grn', 'challan', 'extra') then raise exception 'Unknown receipt file kind'; end if;
  if v_path is null or v_name is null then raise exception 'A receipt file is missing its name'; end if;
  -- The server action stores under the PO's folder; anything else is a forged path.
  if v_path not like p_order::text || '/%' then raise exception 'Invalid file path'; end if;
  if v_kind <> 'extra' and exists (
    select 1 from public.procurement_receipt_files where receipt_id = p_receipt and kind = v_kind
  ) then
    raise exception 'This receipt already has a %; it cannot be replaced',
      case v_kind when 'grn' then 'GRN' else 'challan' end;
  end if;

  insert into public.procurement_receipt_files (receipt_id, kind, name, storage_path)
  values (p_receipt, v_kind, v_name, v_path);
end;
$$;

create or replace function public.list_order_receipts(p_order uuid)
returns table (
  id uuid, received_on date, notes text,
  recorded_by uuid, recorded_name text, created_at timestamptz,
  invoice_id uuid, invoice_ref text, invoice_no text,
  lines jsonb, files jsonb
)
language sql stable security definer set search_path = public
as $$
  select
    r.id, r.received_on, r.notes,
    r.recorded_by, coalesce(p.full_name, p.email), r.created_at,
    r.invoice_id,
    coalesce(fi.vendor_invoice_no, fi.invoice_no),
    r.invoice_no,
    coalesce((
      select jsonb_agg(jsonb_build_object(
               'description', ol.description,
               'unit', ol.unit,
               'qty_received', rl.qty_received)
             order by ol.sort)
      from public.procurement_receipt_lines rl
      join public.procurement_order_lines ol on ol.id = rl.order_line_id
      where rl.receipt_id = r.id
    ), '[]'::jsonb),
    coalesce((
      -- GRN, then challan, then extras in the order they were added.
      select jsonb_agg(jsonb_build_object('id', f.id, 'kind', f.kind, 'name', f.name)
             order by array_position(array['grn', 'challan', 'extra'], f.kind), f.created_at)
      from public.procurement_receipt_files f
      where f.receipt_id = r.id
    ), '[]'::jsonb)
  from public.procurement_receipts r
  left join public.profiles p          on p.id = r.recorded_by
  left join public.finance_invoices fi on fi.id = r.invoice_id
  where r.order_id = p_order
    and public.can_order(p_order, 'read')
  order by r.received_on desc, r.created_at desc;
$$;

-- Unchanged from 0114 except for the challan check.
create or replace function public.record_receipt(
  p_order uuid, p_received_on date, p_notes text, p_lines jsonb,
  p_invoice uuid default null, p_invoice_no text default null,
  p_files jsonb default '[]'::jsonb
)
returns uuid
language plpgsql security definer set search_path = public
as $$
declare
  v_project uuid; v_status public.procurement_order_status;
  v_receipt uuid; a jsonb; v_ol uuid; v_qty numeric; v_ordered numeric; v_received numeric;
begin
  select project_id, status into v_project, v_status
  from public.procurement_orders where id = p_order for update;
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'procurement.receipt', 'create') then
    raise exception 'Not authorized to record receipts on this project';
  end if;
  if v_status <> 'issued' then raise exception 'Only a released PO can receive goods'; end if;
  if p_lines is null or jsonb_array_length(p_lines) = 0 then
    raise exception 'Enter at least one received quantity';
  end if;
  if (select count(*) from jsonb_array_elements(coalesce(p_files, '[]'::jsonb)) f
      where f->>'kind' = 'grn') <> 1 then
    raise exception 'Attach the GRN for this delivery';
  end if;
  if (select count(*) from jsonb_array_elements(coalesce(p_files, '[]'::jsonb)) f
      where f->>'kind' = 'challan') <> 1 then
    raise exception 'Attach the delivery challan';
  end if;
  -- A linked invoice must belong to this PO, or the receipt would point at
  -- another order's bill.
  if p_invoice is not null and not exists (
    select 1 from public.finance_invoices where id = p_invoice and order_id = p_order
  ) then
    raise exception 'That invoice does not belong to this purchase order';
  end if;

  insert into public.procurement_receipts (order_id, received_on, notes, invoice_id, invoice_no)
  values (p_order, coalesce(p_received_on, current_date), nullif(trim(p_notes), ''),
          p_invoice, nullif(trim(p_invoice_no), ''))
  returning id into v_receipt;

  for a in select value from jsonb_array_elements(p_lines) loop
    v_ol  := (a->>'order_line_id')::uuid;
    v_qty := coalesce((a->>'qty')::numeric, 0);
    if v_qty <= 0 then continue; end if;

    select qty_ordered into v_ordered
    from public.procurement_order_lines where id = v_ol and order_id = p_order;
    if v_ordered is null then raise exception 'A line is not on this PO'; end if;

    select coalesce(sum(rl.qty_received), 0) into v_received
    from public.procurement_receipt_lines rl
    join public.procurement_receipts r on r.id = rl.receipt_id
    where rl.order_line_id = v_ol and r.order_id = p_order;

    if v_received + v_qty > v_ordered then
      raise exception 'Received quantity exceeds the ordered quantity on a line';
    end if;

    insert into public.procurement_receipt_lines (receipt_id, order_line_id, qty_received)
    values (v_receipt, v_ol, v_qty);
  end loop;

  for a in select value from jsonb_array_elements(p_files) loop
    perform public.procurement_add_receipt_file_row(v_receipt, p_order, a);
  end loop;

  if not exists (
    select 1 from public.procurement_order_lines ol
    where ol.order_id = p_order
      and ol.qty_ordered > coalesce((
        select sum(rl.qty_received) from public.procurement_receipt_lines rl
        join public.procurement_receipts r on r.id = rl.receipt_id
        where rl.order_line_id = ol.id
      ), 0)
  ) then
    update public.procurement_orders set status = 'closed' where id = p_order;
  end if;

  return v_receipt;
end;
$$;

-- ── 2. Released POs, for the export ──────────────────────────────────────────
-- Released means it went out to the vendor and still stands: issued, being
-- amended, or closed. Drafts and cancelled POs are left out.
create or replace function public.project_released_orders(p_project uuid)
returns table (
  po_number text, version_no integer, status public.procurement_order_status, issued_at timestamptz,
  vendor_name text, vendor_gstin text, vendor_trade text, acceptance_on_file boolean, lines jsonb
)
language sql stable security definer set search_path = public
as $$
  select o.po_number, o.version_no, o.status, o.issued_at,
         v.name, v.gst, v.trade, o.acceptance_file is not null,
         coalesce((
           select jsonb_agg(jsonb_build_object(
                    'description', ol.description, 'unit', ol.unit, 'location', ol.location,
                    'qty_ordered', ol.qty_ordered, 'rate', ol.rate, 'budget_rate', ol.budget_rate,
                    'qty_received', coalesce((select sum(rl.qty_received) from public.procurement_receipt_lines rl
                                              where rl.order_line_id = ol.id), 0))
                  order by ol.sort)
           from public.procurement_order_lines ol where ol.order_id = o.id), '[]'::jsonb)
  from public.procurement_orders o
  join public.procurement_vendors v on v.id = o.vendor_id
  where o.project_id = p_project
    and o.status in ('issued', 'amending', 'closed')
    and public.has_project_permission(p_project, 'procurement.order', 'read')
  order by o.issued_at, o.po_number;
$$;
revoke execute on function public.project_released_orders(uuid) from public, anon;
grant execute on function public.project_released_orders(uuid) to authenticated;
