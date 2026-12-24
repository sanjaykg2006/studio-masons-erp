-- Studio-Masons ERP — a PO closes when its goods are in AND it is fully invoiced.
-- Run AFTER 0124_short_morning_reminder.sql.
--
-- THE RULES (owner, 24 Dec 2026)
--   * Closed = every item received and invoices booked for the whole PO value.
--     Until both are true a released PO stays Issued.
--   * An invoice counts once Accounts has approved it. Before-GST value against
--     before-GST value; being short by up to ₹1 is only rounding.
--   * If that stops being true (the PO is changed), it is Issued again.
--   * As before, a PO whose goods are all in can't be cancelled.

create or replace function public.order_goods_done(p_order uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select not exists (
    select 1 from public.procurement_order_lines ol
    where ol.order_id = p_order
      and ol.qty_ordered > coalesce((
        select sum(rl.qty_received) from public.procurement_receipt_lines rl where rl.order_line_id = ol.id), 0));
$$;
revoke execute on function public.order_goods_done(uuid) from public, anon, authenticated;

-- order_invoiced_base (0109) also counts invoices still with Accounts: right for
-- the PO's limit, too early for closing it.
create or replace function public.order_booked_base(p_order uuid)
returns numeric
language sql stable security definer set search_path = public
as $$
  select coalesce(sum(i.base_value), 0) from public.finance_invoices i
  where i.order_id = p_order and i.status = 'approved';
$$;
revoke execute on function public.order_booked_base(uuid) from public, anon, authenticated;

create or replace function public.order_invoice_done(p_order uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select public.order_booked_base(p_order) >= public.order_total_value(p_order) - 1
     and (public.order_booked_base(p_order) > 0 or public.order_total_value(p_order) = 0);
$$;
revoke execute on function public.order_invoice_done(uuid) from public, anon, authenticated;

create or replace function public.sync_order_closed(p_order uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare v_status public.procurement_order_status; v_done boolean;
begin
  select status into v_status from public.procurement_orders where id = p_order for update;
  if v_status is null or v_status not in ('issued', 'closed') then return; end if;
  v_done := public.order_goods_done(p_order) and public.order_invoice_done(p_order);
  if v_done and v_status = 'issued' then
    -- Closed settles a cancellation nobody had decided yet.
    update public.procurement_orders
       set status = 'closed', cancel_requested_by = null, cancel_requested_at = null, cancel_reason = null
     where id = p_order;
  elsif not v_done and v_status = 'closed' then
    update public.procurement_orders set status = 'issued' where id = p_order;
  end if;
end;
$$;
revoke execute on function public.sync_order_closed(uuid) from public, anon, authenticated;

-- ── When it is checked: a delivery, an invoice, a PO going live again ────────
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

  perform public.sync_order_closed(p_order);

  return v_receipt;
end;
$$;

create or replace function public.sync_order_on_invoice()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if tg_op <> 'INSERT' then perform public.sync_order_closed(old.order_id); end if;
  if tg_op = 'INSERT' or (tg_op = 'UPDATE' and new.order_id <> old.order_id) then
    perform public.sync_order_closed(new.order_id);
  end if;
  return null;
end;
$$;
revoke execute on function public.sync_order_on_invoice() from public, anon, authenticated;
drop trigger if exists finance_invoices_close_order on public.finance_invoices;
create trigger finance_invoices_close_order
  after insert or delete or update of status, base_value, order_id on public.finance_invoices
  for each row execute function public.sync_order_on_invoice();

create or replace function public.sync_order_on_release()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  perform public.sync_order_closed(new.id);
  return null;
end;
$$;
revoke execute on function public.sync_order_on_release() from public, anon, authenticated;
drop trigger if exists procurement_orders_close on public.procurement_orders;
create trigger procurement_orders_close
  after update of status on public.procurement_orders
  for each row when (old.status = 'amending' and new.status = 'issued')
  execute function public.sync_order_on_release();

-- ── Cancelling ───────────────────────────────────────────────────────────────
create or replace function public.request_order_cancel(p_order uuid, p_reason text)
returns void
language plpgsql security definer set search_path = public
as $$
declare v_project uuid; v_status public.procurement_order_status;
begin
  select project_id, status into v_project, v_status
  from public.procurement_orders where id = p_order;
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'procurement.order', 'update') then
    raise exception 'Not authorized to request a cancellation';
  end if;
  if v_status <> 'issued' then raise exception 'Only a released PO can be cancelled'; end if;
  if public.order_goods_done(p_order) then
    raise exception 'All its goods are received, so this PO can''t be cancelled';
  end if;
  if nullif(trim(p_reason), '') is null then raise exception 'Give a reason for the cancellation'; end if;

  update public.procurement_orders
     set cancel_requested_by = auth.uid(), cancel_requested_at = now(),
         cancel_reason = trim(p_reason)
   where id = p_order;
end;
$$;

create or replace function public.approve_order_cancel(p_order uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_project uuid; v_status public.procurement_order_status; v_req timestamptz; v_by uuid;
begin
  select project_id, status, cancel_requested_at, cancel_requested_by
    into v_project, v_status, v_req, v_by
  from public.procurement_orders where id = p_order for update;
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'procurement.order', 'approve') then
    raise exception 'Not authorized to approve a cancellation (Director)';
  end if;
  if v_req is null then raise exception 'No cancellation has been requested'; end if;
  if v_by = auth.uid() then raise exception 'You can''t approve your own request'; end if;
  if v_status <> 'issued' then raise exception 'Only a released PO can be cancelled'; end if;
  if public.order_goods_done(p_order) then
    raise exception 'All its goods are received, so this PO can''t be cancelled';
  end if;

  update public.procurement_orders
     set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
   where id = p_order;
end;
$$;

-- ── What the screens read ────────────────────────────────────────────────────
drop function if exists public.list_po_tracker();
create function public.list_po_tracker()
returns table (
  id uuid, po_number text, version_no integer, status public.procurement_order_status,
  project_id uuid, project_code text, project_name text, vendor_name text,
  raised_at timestamptz, raised_by text, issued_at timestamptz,
  base numeric, cgst numeric, sgst numeric, igst numeric, tax numeric, gst_kind text,
  received numeric, invoiced numeric, goods_done boolean, invoice_done boolean, approval_status text, stage_label text,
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
         public.order_booked_base(o.id), public.order_goods_done(o.id), public.order_invoice_done(o.id),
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

drop function if exists public.list_order_invoices(uuid);
create function public.list_order_invoices(p_order uuid)
returns table (id uuid, label text, vendor_invoice_date date, base numeric, status public.finance_invoice_status)
language sql stable security definer set search_path = public
as $$
  select i.id, coalesce(i.vendor_invoice_no, i.invoice_no) || ' · ' || i.invoice_no,
         i.vendor_invoice_date, i.base_value, i.status
  from public.finance_invoices i
  where i.order_id = p_order and public.can_order(p_order, 'read')
  order by i.vendor_invoice_date desc;
$$;
revoke execute on function public.list_order_invoices(uuid) from public, anon;
grant execute on function public.list_order_invoices(uuid) to authenticated;

-- POs closed under the old rule (goods only) follow the new one.
do $$
declare r record;
begin
  for r in select id from public.procurement_orders where status in ('issued', 'closed') loop
    perform public.sync_order_closed(r.id);
  end loop;
end $$;
