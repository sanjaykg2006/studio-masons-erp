-- Studio-Masons ERP — PO versions: "PO-006 (v2)", on hold while amended, one document per version.
-- Run AFTER 0125_po_closes_when_invoiced.sql.
--
-- THE RULES (owner, 25 Dec 2026)
--   * From its second version a PO reads "PO-006 (v2)" everywhere, its document included.
--   * While a PO is amended it is on hold: no goods received, no invoice entered,
--     approved or booked, no advance asked for, approved or paid. Invoices already
--     booked can still be paid: that money is owed whatever the new version says.
--   * An amended PO stays on hold after its release until its new PO document is
--     generated and the vendor's acceptance letter for that version is uploaded.
--   * The PO document is generated once per version, after release, and saved as it
--     is generated. Nobody uploads one. A mistake in it is corrected by amending.
--   * Earlier versions' documents are kept. Undoing an amendment brings them back.

create or replace function public.po_label(p_number text, p_version integer)
returns text
language sql immutable set search_path = public
as $$
  select p_number || case when p_version > 1 then ' (v' || p_version || ')' else '' end;
$$;

-- ── 1. On hold ───────────────────────────────────────────────────────────────
-- Why nothing may be done on a PO just now; null when it can be used.
create or replace function public.order_on_hold(p_order uuid)
returns text
language sql stable security definer set search_path = public
as $$
  select case
    when o.status = 'amending' then
      public.po_label(o.po_number, o.version_no) || ' is being amended. It is on hold until the new version is released.'
    when o.status = 'cancelled' or o.version_no = 1 then null
    when o.po_file is null then
      public.po_label(o.po_number, o.version_no) || ' is on hold until its new PO document is generated and the vendor''s acceptance letter is uploaded.'
    when o.acceptance_file is null then
      public.po_label(o.po_number, o.version_no) || ' is on hold until the vendor''s acceptance letter for this version is uploaded.'
  end
  from public.procurement_orders o where o.id = p_order;
$$;
revoke execute on function public.order_on_hold(uuid) from public, anon, authenticated;

create or replace function public.assert_order_usable(p_order uuid)
returns void
language plpgsql stable security definer set search_path = public
as $$
declare v_why text := public.order_on_hold(p_order);
begin
  if v_why is not null then raise exception '%', v_why; end if;
end;
$$;
revoke execute on function public.assert_order_usable(uuid) from public, anon, authenticated;

-- ── 2. Each version's documents ──────────────────────────────────────────────
alter table public.procurement_order_amendments
  add column if not exists prev_po_file text,
  add column if not exists prev_acceptance_file text,
  add column if not exists prev_billing_branch_id uuid references public.billing_branches (id);

-- However an amendment is opened (by the buyer, or by an approved intent), the
-- old version's papers move onto it and the PO starts its new version without any.
create or replace function public.amendment_keeps_papers()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  select o.po_file, o.acceptance_file, o.billing_branch_id
    into new.prev_po_file, new.prev_acceptance_file, new.prev_billing_branch_id
  from public.procurement_orders o where o.id = new.order_id;
  update public.procurement_orders set po_file = null, acceptance_file = null where id = new.order_id;
  return new;
end;
$$;
revoke execute on function public.amendment_keeps_papers() from public, anon, authenticated;
drop trigger if exists procurement_order_amendments_papers on public.procurement_order_amendments;
create trigger procurement_order_amendments_papers
  before insert on public.procurement_order_amendments
  for each row execute function public.amendment_keeps_papers();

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
         po_file = v_amend.prev_po_file,
         acceptance_file = v_amend.prev_acceptance_file,
         billing_branch_id = coalesce(v_amend.prev_billing_branch_id, billing_branch_id),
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

-- 'po' is the document the ERP generated: once per version, never replaced.
create or replace function public.set_order_document(p_order uuid, p_kind text, p_path text)
returns void
language plpgsql security definer set search_path = public
as $$
declare o public.procurement_orders;
begin
  select * into o from public.procurement_orders where id = p_order for update;
  if o.id is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(o.project_id, 'procurement.order', 'issue') then
    raise exception 'Not authorized to attach PO documents';
  end if;
  if p_kind not in ('po', 'acceptance') then raise exception 'Unknown document kind'; end if;
  if o.status not in ('issued', 'closed') then
    raise exception 'Release % first', public.po_label(o.po_number, o.version_no);
  end if;
  if p_kind = 'po' then
    if o.po_file is not null then
      raise exception 'The PO document for % is already generated. Amend the PO to change it.', public.po_label(o.po_number, o.version_no);
    end if;
    update public.procurement_orders set po_file = p_path where id = p_order;
  else
    if o.po_file is null then raise exception 'Generate the PO document first'; end if;
    update public.procurement_orders set acceptance_file = p_path where id = p_order;
  end if;
end;
$$;

create or replace function public.list_order_versions(p_order uuid)
returns table (id uuid, version_no integer, note text, replaced_at timestamptz, replaced_by text,
               has_po boolean, has_acceptance boolean)
language sql stable security definer set search_path = public
as $$
  select a.id, a.version_no, a.note, a.created_at, coalesce(p.full_name, p.email),
         a.prev_po_file is not null, a.prev_acceptance_file is not null
  from public.procurement_order_amendments a
  left join public.profiles p on p.id = a.created_by
  where a.order_id = p_order and a.cancelled_at is null and public.can_order(p_order, 'read')
  order by a.version_no desc;
$$;
revoke execute on function public.list_order_versions(uuid) from public, anon;
grant execute on function public.list_order_versions(uuid) to authenticated;

-- The branch prints on the PO document, so it can't change under one already generated.
create or replace function public.set_order_terms(
  p_order uuid, p_fixed boolean, p_start date, p_end date, p_branch uuid
)
returns void language plpgsql security definer set search_path = public as $$
declare v_project uuid;
begin
  v_project := public.procurement_order_project(p_order);
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'finance.advance', 'update') then
    raise exception 'Not authorized to set PO terms';
  end if;
  if exists (select 1 from public.procurement_orders o
             where o.id = p_order and o.po_file is not null and o.billing_branch_id is distinct from p_branch) then
    raise exception 'The PO document is already generated for this billing branch. Amend the PO to change the branch.';
  end if;
  if p_fixed and (p_start is null or p_end is null) then
    raise exception 'A fixed contract needs both a start and end date';
  end if;
  update public.procurement_orders
     set fixed_contract = coalesce(p_fixed, false),
         contract_start = case when p_fixed then p_start else null end,
         contract_end   = case when p_fixed then p_end   else null end,
         billing_branch_id = p_branch
   where id = p_order;
end;
$$;

-- ── 3. What waits while a PO is on hold ──────────────────────────────────────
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
  perform public.assert_order_usable(p_order);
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

create or replace function public.create_invoice(
  p_order uuid, p_vendor_invoice_no text, p_vendor_invoice_date date,
  p_due_date date, p_lines jsonb, p_file text, p_remarks text
)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_project uuid; v_vendor uuid; v_ostatus public.procurement_order_status;
  v_accept text; v_fixed boolean; v_cstart date; v_cend date;
  v_base numeric := 0; v_gst numeric := 0; v_total numeric; v_seq int;
  v_invoice uuid; a jsonb; v_i int := 0; v_b numeric; v_s numeric; v_c numeric; v_ig numeric;
begin
  select project_id, vendor_id, status, acceptance_file, fixed_contract, contract_start, contract_end
    into v_project, v_vendor, v_ostatus, v_accept, v_fixed, v_cstart, v_cend
  from public.procurement_orders where id = p_order;
  if v_project is null then raise exception 'Purchase order not found'; end if;
  if not public.has_project_permission(v_project, 'finance.invoice', 'create') then
    raise exception 'Not authorized to enter invoices on this project';
  end if;
  perform public.assert_order_usable(p_order);
  if v_ostatus not in ('issued', 'closed') then
    raise exception 'Invoices can only be raised against a released purchase order';
  end if;
  if v_accept is null then
    raise exception 'Upload the vendor''s acceptance letter on the purchase order before invoicing';
  end if;
  if coalesce(trim(p_vendor_invoice_no), '') = '' then raise exception 'Enter the vendor''s invoice number'; end if;
  if p_vendor_invoice_date is null then raise exception 'Enter the vendor''s invoice date'; end if;

  -- Fixed-contract window check.
  if v_fixed then
    if (v_cstart is not null and p_vendor_invoice_date < v_cstart)
       or (v_cend is not null and p_vendor_invoice_date > v_cend) then
      raise exception 'Invoice date % is outside the vendor''s contract period (% to %)',
        p_vendor_invoice_date, v_cstart, v_cend;
    end if;
  end if;

  -- Invoice numbers run per project, and the duplicate check must see a bill
  -- someone else is saving right now, so two people saving at once take turns.
  perform pg_advisory_xact_lock(hashtextextended('invoice-vendor:' || v_vendor::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('invoice-number:' || v_project::text, 0));

  -- Duplicate guard: same vendor + vendor invoice number, not rejected.
  if exists (
    select 1 from public.finance_invoices
    where vendor_id = v_vendor and lower(vendor_invoice_no) = lower(trim(p_vendor_invoice_no))
      and status <> 'rejected'
  ) then
    raise exception 'An invoice with number "%" already exists for this vendor', trim(p_vendor_invoice_no);
  end if;

  -- Tally the base + GST from the lines (at least one positive base required).
  if p_lines is null or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one invoice line';
  end if;
  for a in select value from jsonb_array_elements(p_lines) loop
    v_b := coalesce((a->>'base')::numeric, 0);
    if v_b <= 0 then continue; end if;
    v_s := coalesce((a->>'sgst')::numeric, 0);
    v_c := coalesce((a->>'cgst')::numeric, 0);
    v_ig := coalesce((a->>'igst')::numeric, 0);
    v_base := v_base + v_b;
    v_gst  := v_gst + v_b * (v_s + v_c + v_ig) / 100;
  end loop;
  if v_base <= 0 then raise exception 'Enter a base value on at least one line'; end if;
  v_gst   := round(v_gst, 2);
  v_total := round(v_base + v_gst, 2);

  -- Note: the PO cap (cumulative base ≤ PO value) is NOT blocked at entry. An
  -- over-cap invoice is created but flagged (see invoice_over_cap); Director approval
  -- is blocked until a Director/MD records an override (bypass_invoice_cap).

  -- Next internal number = highest existing suffix + 1 (so deleting a draft can't
  -- make a later invoice reuse a number).
  select coalesce(max(nullif(regexp_replace(invoice_no, '\D', '', 'g'), '')::int), 0) + 1
    into v_seq from public.finance_invoices where project_id = v_project;
  insert into public.finance_invoices
    (project_id, order_id, vendor_id, invoice_no, vendor_invoice_no, vendor_invoice_date,
     due_date, base_value, gst_amount, amount_total, amount_payable, file_path, remarks)
  values
    (v_project, p_order, v_vendor, 'SM-INV-' || lpad(v_seq::text, 4, '0'),
     trim(p_vendor_invoice_no), p_vendor_invoice_date, p_due_date,
     v_base, v_gst, v_total, v_total, nullif(trim(p_file), ''), nullif(trim(p_remarks), ''))
  returning id into v_invoice;

  for a in select value from jsonb_array_elements(p_lines) loop
    v_b := coalesce((a->>'base')::numeric, 0);
    if v_b <= 0 then continue; end if;
    insert into public.finance_invoice_lines (invoice_id, base, sgst, cgst, igst, sort)
    values (v_invoice, v_b, coalesce((a->>'sgst')::numeric, 0),
            coalesce((a->>'cgst')::numeric, 0), coalesce((a->>'igst')::numeric, 0), v_i);
    v_i := v_i + 1;
  end loop;

  return v_invoice;
end;
$$;

create or replace function public.apply_invoice_director_approval(p_invoice uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_status public.finance_invoice_status; v_order uuid;
begin
  select order_id into v_order from public.finance_invoices where id = p_invoice;
  if v_order is null then raise exception 'Invoice not found'; end if;
  perform 1 from public.procurement_orders where id = v_order for update;
  select status into v_status from public.finance_invoices where id = p_invoice;
  if v_status <> 'pending_director' then raise exception 'This invoice is not awaiting director approval'; end if;
  perform public.assert_order_usable(v_order);
  if public.invoice_over_cap(p_invoice)
     and (select cap_bypass_at from public.finance_invoices where id = p_invoice) is null then
    raise exception 'This invoice is over the PO cap — a Director/MD must override it before approval';
  end if;
  update public.finance_invoices
     set status = 'pending_accounts', director_approved_by = auth.uid(), director_approved_at = now()
   where id = p_invoice;
end;
$$;

create or replace function public.accounts_approve_invoice(
  p_invoice uuid, p_lines jsonb, p_other_charges numeric, p_tds_pct numeric,
  p_deduct_advance boolean, p_advance_amount numeric, p_hold_retention boolean, p_remarks text
)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_project uuid; v_order uuid; v_status public.finance_invoice_status; v_bypass timestamptz;
  v_base numeric := 0; v_gst numeric := 0; v_other numeric; v_subtotal numeric;
  v_adv_rem numeric; v_deduct numeric := 0; v_tds numeric := 0; v_ret numeric := 0; v_payable numeric;
  a jsonb; v_b numeric; v_s numeric; v_c numeric; v_ig numeric; v_i int := 0;
begin
  select project_id, order_id, status, cap_bypass_at
    into v_project, v_order, v_status, v_bypass
  from public.finance_invoices where id = p_invoice;
  if v_project is null then raise exception 'Invoice not found'; end if;
  if not public.has_project_permission(v_project, 'finance.invoice', 'review') then
    raise exception 'Not authorized to book invoices (Accounts)';
  end if;
  if v_status <> 'pending_accounts' then raise exception 'This invoice is not awaiting accounts approval'; end if;
  perform public.assert_order_usable(v_order);

  -- Recompute base + GST from the (possibly adjusted) lines.
  if p_lines is not null and jsonb_array_length(p_lines) > 0 then
    delete from public.finance_invoice_lines where invoice_id = p_invoice;
    for a in select value from jsonb_array_elements(p_lines) loop
      v_b := coalesce((a->>'base')::numeric, 0);
      if v_b <= 0 then continue; end if;
      v_s := coalesce((a->>'sgst')::numeric, 0);
      v_c := coalesce((a->>'cgst')::numeric, 0);
      v_ig := coalesce((a->>'igst')::numeric, 0);
      v_base := v_base + v_b;
      v_gst  := v_gst + v_b * (v_s + v_c + v_ig) / 100;
      insert into public.finance_invoice_lines (invoice_id, base, sgst, cgst, igst, sort)
      values (p_invoice, v_b, v_s, v_c, v_ig, v_i);
      v_i := v_i + 1;
    end loop;
  else
    select coalesce(sum(base), 0), coalesce(sum(base * (sgst + cgst + igst) / 100), 0)
      into v_base, v_gst from public.finance_invoice_lines where invoice_id = p_invoice;
  end if;
  if v_base <= 0 then raise exception 'The invoice needs a base value'; end if;

  -- Re-check the PO cap unless a senior bypass is on file.
  if v_bypass is null then
    if (public.order_invoiced_base(v_order) - (
          select base_value from public.finance_invoices where id = p_invoice
        )) + v_base > public.order_total_value(v_order) then
      raise exception 'The adjusted base value exceeds the PO cap — apply a Director/MD override first';
    end if;
  end if;

  v_gst      := round(v_gst, 2);
  v_other    := round(coalesce(p_other_charges, 0), 2);
  v_subtotal := round(v_base + v_gst + v_other, 2);   -- the full bill: base + GST + other

  -- Advance recovery (capped at what's left on the PO advance and the bill).
  if coalesce(p_deduct_advance, false) then
    v_adv_rem := public.order_advance_remaining(v_order);
    v_deduct  := least(coalesce(p_advance_amount, 0), v_subtotal, v_adv_rem);
    if v_deduct < 0 then v_deduct := 0; end if;
  end if;

  -- TDS is charged on the WORK value (base + other charges); GST is excluded.
  v_tds := round((v_base + v_other) * coalesce(p_tds_pct, 0) / 100, 2);

  -- Retention is 5% of the BASE (work) value.
  if coalesce(p_hold_retention, false) then
    v_ret := round(v_base * 0.05, 2);
  end if;

  v_payable := greatest(0, round(v_subtotal - v_deduct - v_tds - v_ret, 2));

  update public.finance_invoices set
    status = 'approved',
    base_value = v_base, gst_amount = v_gst, other_charges = v_other,
    amount_total = v_subtotal,
    tds_pct = p_tds_pct, tds_amount = v_tds,
    advance_deducted = v_deduct,
    retention_held = coalesce(p_hold_retention, false), retention_amount = v_ret,
    amount_payable = v_payable,
    remarks = coalesce(nullif(trim(p_remarks), ''), remarks),
    accounts_approved_by = auth.uid(), accounts_approved_at = now()
  where id = p_invoice;

  -- Consume the advance against the PO.
  if v_deduct > 0 then
    update public.procurement_orders
       set advance_consumed = coalesce(advance_consumed, 0) + v_deduct
     where id = v_order;
  end if;

  -- Open a retention register row, due 12 months out.
  if v_ret > 0 then
    insert into public.finance_retention (project_id, invoice_id, amount, due_date)
    values (v_project, p_invoice, v_ret, (current_date + interval '12 months')::date);
  end if;
end;
$$;

create or replace function public.apply_advance_approval(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_amt numeric; v_tds numeric;
begin
  perform public.assert_order_usable(p_order);
  select advance_requested, advance_tds_pct into v_amt, v_tds
  from public.procurement_orders where id = p_order;
  if coalesce(v_amt, 0) <= 0 then raise exception 'No advance has been requested'; end if;
  update public.procurement_orders
     set advance_approved_by = auth.uid(),
         advance_approved_at = now(),
         advance_payable = v_amt - v_amt * coalesce(v_tds, 0) / 100
   where id = p_order;
end;
$$;

create or replace function public.request_po_advance(p_order uuid, p_amount numeric, p_tds_pct numeric)
returns void language plpgsql security definer set search_path = public as $$
declare v_project uuid;
begin
  v_project := public.procurement_order_project(p_order);
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'finance.advance', 'update') then
    raise exception 'Not authorized to request an advance';
  end if;
  perform public.assert_order_usable(p_order);
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an advance amount'; end if;
  if (select advance_approved_at from public.procurement_orders where id = p_order) is not null then
    raise exception 'The advance is already approved';
  end if;
  -- The approver must decide the amount they were shown.
  perform 1 from public.procurement_orders where id = p_order for update;
  if exists (select 1 from public.approval_requests a
             where a.flow_id = 'advance' and a.item_id = p_order and a.status = 'pending') then
    raise exception 'An advance is already waiting for approval — it can be changed only after it is turned down';
  end if;
  update public.procurement_orders
     set advance_requested = p_amount,
         advance_tds_pct   = coalesce(p_tds_pct, 0)
   where id = p_order;
end;
$$;

create or replace function public.pay_po_advance(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_project uuid; v_approved timestamptz; v_paid timestamptz;
begin
  select project_id, advance_approved_at, advance_paid_at into v_project, v_approved, v_paid
  from public.procurement_orders where id = p_order for update;
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'finance.advance', 'issue') then
    raise exception 'Not authorized to pay advances (Accounts)';
  end if;
  perform public.assert_order_usable(p_order);
  if v_approved is null then raise exception 'The advance must be approved first'; end if;
  if v_paid is not null then raise exception 'This advance is already paid'; end if;
  update public.procurement_orders
     set advance_paid_by = auth.uid(), advance_paid_at = now()
   where id = p_order;
end;
$$;

create or replace function public.sync_order_closed(p_order uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare v_status public.procurement_order_status; v_done boolean;
begin
  select status into v_status from public.procurement_orders where id = p_order for update;
  if v_status is null or v_status not in ('issued', 'closed') then return; end if;
  v_done := public.order_goods_done(p_order) and public.order_invoice_done(p_order)
            and public.order_on_hold(p_order) is null;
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

-- The last paper can be what an amended PO was waiting for.
drop trigger if exists procurement_orders_papers_close on public.procurement_orders;
create trigger procurement_orders_papers_close
  after update of po_file, acceptance_file on public.procurement_orders
  for each row when (new.status = 'issued' and old.status = 'issued')
  execute function public.sync_order_on_release();

-- ── 4. The version in every name, and the hold where people work ─────────────
create or replace function public.approval_title(p_flow text, p_item uuid)
returns text
language sql stable security definer set search_path = public
as $$
  select concat_ws(' · ', (select f.label from public.approval_flows f where f.id = p_flow),
    case
      when p_flow in ('order', 'advance') then (select public.po_label(o.po_number, o.version_no) from public.procurement_orders o where o.id = p_item)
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

create or replace function public.list_waiting_approvals()
returns table (
  id uuid, flow_id text, flow_label text, item_id uuid,
  project_id uuid, project_label text, item_ref text, amount numeric,
  requester_name text, raised_at timestamptz, waiting_since timestamptz,
  stage_label text, stage_no integer, stage_count integer, approver_label text,
  can_approve text[], admin_backup text[]
)
language sql stable security definer set search_path = public
as $$
  with w as (
    select a.*, a.stages -> a.current as s,
           nullif(a.stages -> a.current ->> 'role_id', '')::uuid as role_id,
           coalesce((a.stages -> a.current ->> 'block_own')::boolean, true) as block_own
    from public.approval_requests a
    where a.status = 'pending'
      -- The daily stuck-approvals email reads it with the service key.
      and (public.has_permission('access', 'read') or auth.role() = 'service_role')
  ),
  -- People who already gave a stage of the item, or raised it when it blocks
  -- that: they can't give this one, administrators included.
  barred as (
    select w.id as request_id, d.decided_by as user_id
    from w join public.approval_decisions d on d.request_id = w.id
    union
    select w.id, w.requester from w where w.block_own and w.requester is not null
  ),
  eligible as (
    select w.id as request_id, p.id as user_id, coalesce(p.full_name, p.email) as name
    from w
    join public.profiles p on p.deactivated_at is null
    where case
      when w.s ->> 'approver' = 'dept_lead' then exists (
        select 1 from public.department_leads dl
        where dl.user_id = p.id
          and (
            dl.department_id in (select tm.department_id from public.team_members tm where tm.user_id = w.requester)
            or dl.department_id = (select pr.department_id from public.projects pr where pr.id = w.project_id)
          )
      )
      when (select r.department_id from public.roles r where r.id = w.role_id) is null then
        p.role_id = w.role_id
      else
        w.project_id is not null and (
          exists (
            select 1 from public.project_members m
            where m.project_id = w.project_id and m.user_id = p.id and m.role_id = w.role_id
          )
          or exists (
            select 1 from public.team_members tm
            where tm.user_id = p.id and tm.all_projects and tm.all_projects_role_id = w.role_id
          )
        )
    end
  ),
  admins as (
    select distinct p.id as user_id, coalesce(p.full_name, p.email) as name
    from public.profiles p
    join public.role_permissions rp on rp.role_id = p.role_id and rp.resource = '*'
    where p.deactivated_at is null
  )
  select
    w.id, w.flow_id, f.label, w.item_id,
    w.project_id, coalesce(pr.code, pr.name),
    case w.flow_id
      when 'order'   then (select public.po_label(o.po_number, o.version_no) from public.procurement_orders o where o.id = w.item_id)
      when 'advance' then (select public.po_label(o.po_number, o.version_no) from public.procurement_orders o where o.id = w.item_id)
      when 'vendor'  then (select v.name from public.procurement_vendors v where v.id = w.item_id)
      when 'invoice' then (select i.invoice_no from public.finance_invoices i where i.id = w.item_id)
      when 'payment' then (
        select i.invoice_no from public.finance_payment_requests pq
        join public.finance_invoices i on i.id = pq.invoice_id where pq.id = w.item_id)
      when 'retention_early' then (
        select i.invoice_no from public.finance_retention rt
        join public.finance_invoices i on i.id = rt.invoice_id where rt.id = w.item_id)
      when 'budget'  then (select 'Version ' || b.version_no from public.procurement_budgets b where b.id = w.item_id)
      when 'pettycash' then (select e.description from public.pettycash_entries e where e.id = w.item_id)
    end,
    w.amount,
    coalesce(rq.full_name, rq.email), w.created_at,
    coalesce((select max(d.decided_at) from public.approval_decisions d where d.request_id = w.id), w.created_at),
    w.s ->> 'label', w.current + 1, jsonb_array_length(w.stages),
    case
      when w.s ->> 'approver' = 'dept_lead' then 'Requester''s department lead'
      else (
        select case when ro.department_id is null then ro.label
                    else coalesce(dp.label || '''s ', '') || ro.label end
        from public.roles ro left join public.departments dp on dp.id = ro.department_id
        where ro.id = w.role_id
      )
    end,
    coalesce((
      select array_agg(e.name order by e.name) from eligible e
      where e.request_id = w.id
        and not exists (select 1 from barred b where b.request_id = w.id and b.user_id = e.user_id)
    ), '{}'),
    coalesce((
      select array_agg(ad.name order by ad.name) from admins ad
      where not exists (select 1 from barred b where b.request_id = w.id and b.user_id = ad.user_id)
    ), '{}')
  from w
  join public.approval_flows f on f.id = w.flow_id
  left join public.projects pr on pr.id = w.project_id
  left join public.profiles rq on rq.id = w.requester
  order by w.created_at;
$$;

create or replace function public.approval_item_details(p_flow text, p_item uuid)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare
  v_fields jsonb;
  v_lines  jsonb := '[]'::jsonb;
  v_open   boolean := false;
begin
  if p_flow = 'vendor' then
    select jsonb_build_array(
             jsonb_build_object('label', 'Vendor', 'value', v.name),
             jsonb_build_object('label', 'Type', 'value', initcap(v.type::text)),
             jsonb_build_object('label', 'Trade', 'value', v.trade),
             jsonb_build_object('label', 'Contact', 'value', v.contact_name),
             jsonb_build_object('label', 'Phone', 'value', v.contact_phone),
             jsonb_build_object('label', 'Email', 'value', v.contact_email),
             jsonb_build_object('label', 'GSTIN', 'value', v.gst),
             jsonb_build_object('label', 'PAN', 'value', v.pan),
             jsonb_build_object('label', 'Address', 'value', v.address)),
           public.has_permission('procurement.vendor', 'read')
      into v_fields, v_open
    from public.procurement_vendors v where v.id = p_item and v.status = 'draft';

  elsif p_flow = 'pettycash' then
    select jsonb_build_array(
             jsonb_build_object('label', 'For', 'value', e.description),
             jsonb_build_object('label', 'Amount', 'value', e.amount, 'kind', 'money'),
             jsonb_build_object('label', 'Category', 'value', c.name),
             jsonb_build_object('label', 'Type', 'value',
               case e.kind::text when 'expense' then 'Personal expense' when 'float' then 'Petty cash, cash float' else 'Petty cash, reimbursement' end),
             jsonb_build_object('label', 'Spent on', 'value', e.spent_on, 'kind', 'date'),
             case when e.file_path is null then
               jsonb_build_object('label', 'Voucher', 'value', 'None attached', 'kind', 'warning')
             else
               jsonb_build_object('label', 'Voucher', 'value', 'Attached — open the claim to see it')
             end),
           true
      into v_fields, v_open
    from public.pettycash_entries e
    left join public.pettycash_categories c on c.id = e.category_id
    where e.id = p_item and e.status = 'pending_approval';

  elsif p_flow = 'order' then
    select jsonb_build_array(
             jsonb_build_object('label', 'PO', 'value',
               public.po_label(o.po_number, o.version_no)),
             jsonb_build_object('label', 'Vendor', 'value', v.name),
             jsonb_build_object('label', 'Total', 'kind', 'money', 'value',
               (select coalesce(sum(l.amount), 0) from public.procurement_order_lines l where l.order_id = o.id)),
             jsonb_build_object('label', 'Notes', 'value', o.notes),
             case when public.order_over_budget_now(o.id) then
               jsonb_build_object('label', 'Budget', 'value',
                 'Goes over the budgeted ' || public.order_over_budget_by(o.id), 'kind', 'warning')
             end),
           public.has_project_permission(o.project_id, 'procurement.order', 'read'),
           (select coalesce(jsonb_agg(jsonb_build_object(
                     'description', l.description, 'unit', l.unit, 'qty', l.qty_ordered,
                     'rate', l.rate, 'amount', l.amount) order by l.sort, l.id), '[]'::jsonb)
              from public.procurement_order_lines l where l.order_id = o.id)
      into v_fields, v_open, v_lines
    from public.procurement_orders o
    join public.procurement_vendors v on v.id = o.vendor_id
    where o.id = p_item and o.status in ('draft', 'amending');

  elsif p_flow = 'intent' then
    select jsonb_build_array(
             jsonb_build_object('label', 'Needed by', 'value', i.needed_by, 'kind', 'date'),
             jsonb_build_object('label', 'Notes', 'value', i.notes),
             case when exists (select 1 from public.procurement_intent_lines l
                               where l.intent_id = i.id and l.over_budget) then
               jsonb_build_object('label', 'Budget', 'value', 'Some items go over the budgeted quantity',
                                  'kind', 'warning')
             end),
           public.has_project_permission(i.project_id, 'procurement.intent', 'read'),
           (select coalesce(jsonb_agg(jsonb_build_object(
                     'description', b.description, 'unit', b.unit, 'qty', l.qty_requested)
                     order by b.sort, l.id), '[]'::jsonb)
              from public.procurement_intent_lines l
              join public.procurement_budget_lines b on b.id = l.budget_line_id
             where l.intent_id = i.id)
      into v_fields, v_open, v_lines
    from public.procurement_intents i where i.id = p_item and i.status = 'pending';

  elsif p_flow = 'budget' then
    select jsonb_build_array(
             jsonb_build_object('label', 'Version', 'value', b.version_no::text),
             jsonb_build_object('label', 'Total', 'kind', 'money', 'value',
               (select coalesce(sum(l.amount), 0) from public.procurement_budget_lines l
                  join public.procurement_budget_packages k on k.id = l.package_id
                 where k.budget_id = b.id)),
             jsonb_build_object('label', 'Notes', 'value', b.notes)),
           public.has_project_permission(b.project_id, 'procurement.budget', 'read'),
           -- Package totals: a budget's own lines can run to hundreds.
           (select coalesce(jsonb_agg(jsonb_build_object('description', x.name, 'amount', x.total)
                                      order by x.sort, x.name), '[]'::jsonb)
              from (select k.name, k.sort, coalesce(sum(l.amount), 0) as total
                      from public.procurement_budget_packages k
                      left join public.procurement_budget_lines l on l.package_id = k.id
                     where k.budget_id = b.id
                     group by k.id, k.name, k.sort) x)
      into v_fields, v_open, v_lines
    from public.procurement_budgets b where b.id = p_item;

  elsif p_flow = 'invoice' then
    select jsonb_build_array(
             jsonb_build_object('label', 'Invoice', 'value', i.invoice_no),
             jsonb_build_object('label', 'Vendor', 'value', v.name),
             jsonb_build_object('label', 'Vendor''s invoice no.', 'value', i.vendor_invoice_no),
             jsonb_build_object('label', 'Invoice date', 'value', i.vendor_invoice_date, 'kind', 'date'),
             jsonb_build_object('label', 'PO', 'value', public.po_label(o.po_number, o.version_no)),
             case when public.order_on_hold(o.id) is not null then
               jsonb_build_object('label', 'On hold', 'value', public.order_on_hold(o.id), 'kind', 'warning')
             end,
             jsonb_build_object('label', 'Work value', 'value', i.base_value, 'kind', 'money'),
             jsonb_build_object('label', 'GST', 'value', i.gst_amount, 'kind', 'money'),
             jsonb_build_object('label', 'Total', 'value', i.amount_total, 'kind', 'money'),
             jsonb_build_object('label', 'Due', 'value', i.due_date, 'kind', 'date'),
             jsonb_build_object('label', 'Remarks', 'value', i.remarks),
             case when public.invoice_over_cap(i.id) then
               jsonb_build_object('label', 'PO limit', 'value', 'Takes the PO''s invoices over its value',
                                  'kind', 'warning')
             end),
           public.has_project_permission(i.project_id, 'finance.invoice', 'read')
      into v_fields, v_open
    from public.finance_invoices i
    join public.procurement_vendors v on v.id = i.vendor_id
    join public.procurement_orders o on o.id = i.order_id
    where i.id = p_item and i.status = 'pending_director';

  elsif p_flow = 'payment' then
    select jsonb_build_array(
             jsonb_build_object('label', 'Pay', 'value', q.amount, 'kind', 'money'),
             jsonb_build_object('label', 'Vendor', 'value', v.name),
             jsonb_build_object('label', 'Invoice', 'value', i.invoice_no),
             jsonb_build_object('label', 'Invoice payable', 'value', i.amount_payable, 'kind', 'money'),
             jsonb_build_object('label', 'Priority', 'value', initcap(q.priority)),
             jsonb_build_object('label', 'Notes', 'value', q.notes)),
           public.has_project_permission(q.project_id, 'finance.invoice', 'read')
      into v_fields, v_open
    from public.finance_payment_requests q
    join public.finance_invoices i on i.id = q.invoice_id
    join public.procurement_vendors v on v.id = i.vendor_id
    where q.id = p_item and q.status = 'pending_director';

  elsif p_flow = 'advance' then
    select jsonb_build_array(
             jsonb_build_object('label', 'PO', 'value', public.po_label(o.po_number, o.version_no)),
             case when public.order_on_hold(o.id) is not null then
               jsonb_build_object('label', 'On hold', 'value', public.order_on_hold(o.id), 'kind', 'warning')
             end,
             jsonb_build_object('label', 'Vendor', 'value', v.name),
             jsonb_build_object('label', 'PO total', 'kind', 'money', 'value',
               (select coalesce(sum(l.amount), 0) from public.procurement_order_lines l where l.order_id = o.id)),
             jsonb_build_object('label', 'Advance asked for', 'value', o.advance_requested, 'kind', 'money'),
             jsonb_build_object('label', 'TDS', 'value', o.advance_tds_pct::text || '%'),
             jsonb_build_object('label', 'Payable after TDS', 'value', o.advance_payable, 'kind', 'money')),
           public.has_project_permission(o.project_id, 'finance.invoice', 'read')
      into v_fields, v_open
    from public.procurement_orders o
    join public.procurement_vendors v on v.id = o.vendor_id
    where o.id = p_item and o.advance_requested is not null and o.advance_approved_at is null;

  elsif p_flow = 'retention_early' then
    select jsonb_build_array(
             jsonb_build_object('label', 'Release', 'value', r.amount, 'kind', 'money'),
             jsonb_build_object('label', 'Vendor', 'value', v.name),
             jsonb_build_object('label', 'Held on invoice', 'value', i.invoice_no),
             jsonb_build_object('label', 'PO', 'value', public.po_label(o.po_number, o.version_no)),
             jsonb_build_object('label', 'Not due until', 'value', r.due_date, 'kind', 'date')),
           public.has_project_permission(r.project_id, 'finance.invoice', 'read')
      into v_fields, v_open
    from public.finance_retention r
    join public.finance_invoices i on i.id = r.invoice_id
    join public.procurement_vendors v on v.id = i.vendor_id
    join public.procurement_orders o on o.id = i.order_id
    where r.id = p_item and r.early_requested_at is not null and r.early_approved_at is null;

  elsif p_flow = 'change_order' then
    select jsonb_build_array(
             jsonb_build_object('label', 'Change', 'value', c.title),
             jsonb_build_object('label', 'Why', 'value', c.reason)),
           public.can_view_project(c.project_id)
             and public.has_project_permission(c.project_id, 'project.change', 'read')
      into v_fields, v_open
    from public.project_change_requests c where c.id = p_item and c.status = 'open';

  elsif p_flow in ('brief', 'brief_revision') then
    select jsonb_build_array(
             jsonb_build_object('label', 'Brief', 'value',
               case b.discipline when 'mep' then 'MEP' else initcap(b.discipline::text) end)),
           public.has_project_permission(b.project_id, 'project.brief', 'read')
      into v_fields, v_open
    from public.project_briefs b where b.id = p_item;
  end if;

  if v_fields is null then return null; end if;

  return jsonb_build_object(
    -- Only what is filled in.
    'fields', (select coalesce(jsonb_agg(f order by n), '[]'::jsonb)
                 from jsonb_array_elements(v_fields) with ordinality as x(f, n)
                where jsonb_typeof(f) = 'object' and nullif(trim(f ->> 'value'), '') is not null),
    'lines', v_lines,
    'can_open', coalesce(v_open, false));
end;
$$;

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
    v_title := public.po_label(o.po_number, o.version_no) || case when old.status = 'amending' then ' changed and released' else ' released' end;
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
    v_title := 'Goods received: ' || public.po_label(o.po_number, o.version_no);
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

create or replace function public.get_invoice(p_invoice uuid)
returns table (
  id uuid, invoice_no text, vendor_invoice_no text, vendor_invoice_date date, due_date date,
  vendor_name text, po_number text, order_id uuid, status public.finance_invoice_status,
  base_value numeric, gst_amount numeric, other_charges numeric, amount_total numeric,
  tds_pct numeric, tds_amount numeric, advance_deducted numeric,
  retention_held boolean, retention_amount numeric, amount_payable numeric,
  requested_amount numeric, remaining numeric, file_path text, remarks text,
  advance_remaining numeric, cap_bypassed boolean, over_cap boolean,
  director_approved_name text, accounts_approved_name text,
  can_approve boolean, can_book boolean, can_manage boolean
)
language sql stable security definer set search_path = public as $$
  select i.id, i.invoice_no, i.vendor_invoice_no, i.vendor_invoice_date, i.due_date,
         v.name, public.po_label(o.po_number, o.version_no), i.order_id, i.status,
         i.base_value, i.gst_amount, i.other_charges, i.amount_total,
         i.tds_pct, i.tds_amount, i.advance_deducted,
         i.retention_held, i.retention_amount, i.amount_payable,
         i.requested_amount, greatest(0, i.amount_payable - i.requested_amount),
         i.file_path, i.remarks,
         public.order_advance_remaining(i.order_id), i.cap_bypass_at is not null,
         public.invoice_over_cap(i.id),
         coalesce(dp.full_name, dp.email), coalesce(ap.full_name, ap.email),
         public.has_project_permission(i.project_id, 'finance.invoice', 'approve'),
         public.has_project_permission(i.project_id, 'finance.invoice', 'review'),
         public.has_project_permission(i.project_id, 'finance.invoice', 'manage')
  from public.finance_invoices i
  join public.procurement_vendors v on v.id = i.vendor_id
  join public.procurement_orders o on o.id = i.order_id
  left join public.profiles dp on dp.id = i.director_approved_by
  left join public.profiles ap on ap.id = i.accounts_approved_by
  where i.id = p_invoice
    and public.has_project_permission(i.project_id, 'finance.invoice', 'read');
$$;

create or replace function public.list_project_orders(p_project uuid)
returns table (
  id uuid, po_number text, vendor_id uuid, vendor_name text,
  status public.procurement_order_status,
  finance_reviewed_by uuid, director_approved_by uuid, issued_at timestamptz,
  cancel_requested boolean, line_count bigint, total numeric, budget_total numeric,
  can_review boolean, can_approve boolean, can_issue boolean, can_receive boolean,
  can_cancel boolean, can_approve_cancel boolean,
  approval_id uuid, approval_status text, stage_label text, can_decide boolean
)
language sql stable security definer set search_path = public as $$
  select o.id, public.po_label(o.po_number, o.version_no), o.vendor_id, v.name, o.status,
         o.finance_reviewed_by, o.director_approved_by, o.issued_at,
         (o.cancel_requested_at is not null and o.status = 'issued'),
         (select count(*) from public.procurement_order_lines ol where ol.order_id = o.id),
         (select coalesce(sum(ol.amount), 0) from public.procurement_order_lines ol where ol.order_id = o.id),
         (select coalesce(sum(ol.qty_ordered * coalesce(ol.budget_rate, 0)), 0)
            from public.procurement_order_lines ol where ol.order_id = o.id),
         public.has_project_permission(o.project_id, 'procurement.order', 'review'),
         public.has_project_permission(o.project_id, 'procurement.order', 'approve'),
         public.has_project_permission(o.project_id, 'procurement.order', 'issue'),
         public.has_project_permission(o.project_id, 'procurement.receipt', 'create'),
         public.has_project_permission(o.project_id, 'procurement.order', 'update'),
         public.has_project_permission(o.project_id, 'procurement.order', 'approve'),
         a.id, a.status,
         case when a.status = 'pending' then a.stages -> a.current ->> 'label' end,
         a.status = 'pending' and public.approval_block_reason(a.id) is null
  from public.procurement_orders o
  join public.procurement_vendors v on v.id = o.vendor_id
  left join public.approval_requests a on a.flow_id = 'order' and a.item_id = o.id
  where o.project_id = p_project
    and public.has_project_permission(p_project, 'procurement.order', 'read')
  order by case o.status
             when 'draft' then 0 when 'amending' then 1 when 'issued' then 2
             when 'closed' then 3 else 4 end,
           o.created_at desc;
$$;

drop function if exists public.list_project_invoices(uuid);
create function public.list_project_invoices(p_project uuid)
returns table (
  id uuid, invoice_no text, vendor_invoice_no text, vendor_name text, po_number text,
  vendor_invoice_date date, due_date date, status public.finance_invoice_status,
  base_value numeric, amount_total numeric, amount_payable numeric,
  requested_amount numeric, remaining numeric, days_due integer,
  cap_bypassed boolean, over_cap boolean,
  can_approve boolean, can_book boolean, can_manage boolean,
  can_raise_payment boolean, can_delete boolean,
  approval_id uuid, stage_label text, on_hold text
)
language sql stable security definer set search_path = public as $$
  select i.id, i.invoice_no, i.vendor_invoice_no, v.name, public.po_label(o.po_number, o.version_no),
         i.vendor_invoice_date, i.due_date, i.status,
         i.base_value, i.amount_total, i.amount_payable,
         i.requested_amount, greatest(0, i.amount_payable - i.requested_amount),
         case when i.status = 'approved'
              then (current_date - i.accounts_approved_at::date) else null end,
         i.cap_bypass_at is not null, public.invoice_over_cap(i.id),
         i.status = 'pending_director' and a.id is not null
           and public.approval_block_reason(a.id) is null,
         public.has_project_permission(i.project_id, 'finance.invoice', 'review'),
         public.has_project_permission(i.project_id, 'finance.invoice', 'manage'),
         public.has_project_permission(i.project_id, 'finance.payment', 'create'),
         public.has_project_permission(i.project_id, 'finance.invoice', 'delete'),
         a.id,
         case when i.status = 'pending_director' then a.stages -> a.current ->> 'label' end,
         case when i.status in ('pending_director', 'pending_accounts') then public.order_on_hold(o.id) end
  from public.finance_invoices i
  join public.procurement_vendors v on v.id = i.vendor_id
  join public.procurement_orders o on o.id = i.order_id
  left join public.approval_requests a on a.flow_id = 'invoice' and a.item_id = i.id
  where i.project_id = p_project
    and public.has_project_permission(p_project, 'finance.invoice', 'read')
  order by i.created_at desc;
$$;

revoke execute on function public.list_project_invoices(uuid) from public, anon;
grant execute on function public.list_project_invoices(uuid) to authenticated;

drop function if exists public.list_project_finance_orders(uuid);
create function public.list_project_finance_orders(p_project uuid)
returns table (
  id uuid, po_number text, vendor_id uuid, vendor_name text,
  status public.procurement_order_status, po_total numeric,
  acceptance_on_file boolean, fixed_contract boolean,
  contract_start date, contract_end date,
  billing_branch_id uuid, billing_branch_name text,
  advance_requested numeric, advance_tds_pct numeric, advance_payable numeric,
  advance_consumed numeric, advance_remaining numeric,
  advance_approved_at timestamptz, advance_paid_at timestamptz,
  can_set_terms boolean, can_approve_advance boolean, can_pay_advance boolean,
  advance_approval_id uuid, advance_stage_label text,
  vendor_gstin text, billing_branch_gstin text, on_hold text
)
language sql stable security definer set search_path = public as $$
  select o.id, public.po_label(o.po_number, o.version_no), o.vendor_id, v.name, o.status,
         public.order_total_value(o.id),
         o.acceptance_file is not null,
         o.fixed_contract, o.contract_start, o.contract_end,
         o.billing_branch_id, bb.name,
         o.advance_requested, o.advance_tds_pct, o.advance_payable,
         o.advance_consumed, public.order_advance_remaining(o.id),
         o.advance_approved_at, o.advance_paid_at,
         public.has_project_permission(o.project_id, 'finance.advance', 'update'),
         coalesce(o.advance_requested, 0) > 0 and o.advance_approved_at is null
           and a.id is not null and public.approval_block_reason(a.id) is null,
         public.has_project_permission(o.project_id, 'finance.advance', 'issue'),
         a.id,
         case when a.status = 'pending' then a.stages -> a.current ->> 'label' end,
         v.gst, bb.gstin, public.order_on_hold(o.id)
  from public.procurement_orders o
  join public.procurement_vendors v on v.id = o.vendor_id
  left join public.billing_branches bb on bb.id = o.billing_branch_id
  left join public.approval_requests a on a.flow_id = 'advance' and a.item_id = o.id
  where o.project_id = p_project
    and o.status in ('issued', 'closed', 'amending')
    and public.has_project_permission(p_project, 'finance.advance', 'read')
  order by o.created_at desc;
$$;

revoke execute on function public.list_project_finance_orders(uuid) from public, anon;
grant execute on function public.list_project_finance_orders(uuid) to authenticated;

drop function if exists public.list_po_tracker();
create function public.list_po_tracker()
returns table (
  id uuid, po_number text, version_no integer, status public.procurement_order_status,
  project_id uuid, project_code text, project_name text, vendor_name text,
  raised_at timestamptz, raised_by text, issued_at timestamptz,
  base numeric, cgst numeric, sgst numeric, igst numeric, tax numeric, gst_kind text,
  received numeric, invoiced numeric, goods_done boolean, invoice_done boolean, approval_status text, stage_label text,
  last_remark text, remark_count integer, on_hold text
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
         (select count(*)::int from public.procurement_order_remarks r where r.order_id = o.id),
         public.order_on_hold(o.id)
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
