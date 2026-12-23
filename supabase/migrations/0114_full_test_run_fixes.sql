-- Studio-Masons ERP — closes gaps found by the full test run of 23 Dec 2026.
-- Run AFTER 0113_role_ticks_for_shared_tools.sql.
--
-- WHY
--   1. A PO over its budgeted quantity could be released without the senior
--      sign-off. The button was greyed out, but the database stopped checking
--      when POs moved to generated-from-intent (0053).
--   2. Two people saving at the same moment could each pass a check that only
--      one should: use more material than is on hand, receive more than was
--      ordered, take the same PO or invoice number, or ask for the same money
--      twice. A paid advance could be paid again.
--      And an advance waiting for approval could be raised to a bigger amount,
--      which the approver then signed without seeing it.
--   3. Two approvers clicking together: the second click could approve the NEXT
--      stage when that person was allowed to give it.
--   4. Someone allowed to edit a vendor, brief, budget or project, or to raise a change
--      order, could set it approved by calling the database directly, past the
--      screens and the approval stages.
--
-- WHAT THIS CHANGES
--   1. release_order checks the budget again.
--   2. Those functions lock the row they check, so the second person waits and
--      is then judged on what is really left. A waiting advance can't be changed.
--   3. approval_decide refuses a click whose stage was decided meanwhile.
--   4. guard_direct_status: a direct edit can only make the moves the screens
--      make. The approval functions run as the database owner and are untouched.

-- ── 1. Over-budget POs ───────────────────────────────────────────────────────
create or replace function public.release_order(p_order uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_project uuid; v_status public.procurement_order_status; v_approval text;
begin
  perform public.recompute_order_over_budget(p_order);
  select project_id, status into v_project, v_status
  from public.procurement_orders where id = p_order for update;
  if v_project is null then raise exception 'Order not found'; end if;
  if not public.has_project_permission(v_project, 'procurement.order', 'issue') then
    raise exception 'Not authorized to release orders';
  end if;
  if v_status not in ('draft', 'amending') then raise exception 'This PO is not awaiting release'; end if;

  select a.status into v_approval from public.approval_requests a
  where a.flow_id = 'order' and a.item_id = p_order;
  if v_approval is null then
    raise exception 'This PO has no approval yet — send it for approval first';
  elsif v_approval = 'pending' then
    raise exception 'This PO is still going through its approval stages';
  elsif v_approval = 'rejected' then
    raise exception 'This PO was rejected — send it for approval again first';
  end if;

  if public.order_over_budget_now(p_order) and not exists (
    select 1 from public.procurement_orders where id = p_order and senior_bypass_by is not null
  ) then
    raise exception 'This PO is over budget — it needs the senior sign-off before release';
  end if;

  update public.procurement_orders
     set status = 'issued', issued_by = auth.uid(), issued_at = now()
   where id = p_order;
end;
$$;

-- ── 2. One at a time ─────────────────────────────────────────────────────────
create or replace function public.record_consumption(
  p_project uuid, p_budget_line uuid, p_qty numeric, p_on date, p_note text
)
returns uuid
language plpgsql security definer set search_path = public
as $$
declare v_received numeric; v_consumed numeric; v_on_hand numeric; v_id uuid;
begin
  if not public.has_project_permission(p_project, 'inventory.stock', 'create') then
    raise exception 'Not authorized to record consumption on this project';
  end if;
  if p_qty is null or p_qty <= 0 then
    raise exception 'Enter a quantity greater than zero';
  end if;
  if not exists (
    select 1
    from public.procurement_budget_lines bl
    join public.procurement_budget_packages pk on pk.id = bl.package_id
    join public.procurement_budgets b on b.id = pk.budget_id
    where bl.id = p_budget_line and b.project_id = p_project
  ) then
    raise exception 'That item is not in this project''s budget';
  end if;

  -- One at a time per material, or two people could each use the last of it.
  perform 1 from public.procurement_budget_lines where id = p_budget_line for update;

  v_received := public.inventory_line_received(p_project, p_budget_line);
  select coalesce(sum(qty), 0) into v_consumed
  from public.inventory_consumption
  where project_id = p_project and budget_line_id = p_budget_line;

  v_on_hand := v_received - v_consumed;
  if p_qty > v_on_hand then
    raise exception 'Only % on hand — cannot consume %', v_on_hand, p_qty;
  end if;

  insert into public.inventory_consumption (project_id, budget_line_id, qty, consumed_on, note)
  values (p_project, p_budget_line, p_qty, coalesce(p_on, current_date), nullif(trim(p_note), ''))
  returning id into v_id;
  return v_id;
end;
$$;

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

  -- PO numbers run per project, so two people generating at once take turns.
  perform pg_advisory_xact_lock(hashtextextended('po-number:' || v_project::text, 0));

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

    select count(*) + 1 into v_seq from public.procurement_orders where project_id = v_project;
    insert into public.procurement_orders (project_id, intent_id, vendor_id, po_number, support_file)
    values (v_project, p_intent, v_vendor, 'PO-' || lpad(v_seq::text, 3, '0'), v_doc)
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
      v_made := v_made + 1;
    end if;
  end loop;

  if v_made = 0 then raise exception 'Nothing to order — these lines are already covered'; end if;
  return v_made;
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
  if v_ostatus not in ('issued', 'closed', 'amending') then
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

create or replace function public.raise_payment_request(
  p_invoice uuid, p_amount numeric, p_priority text, p_notes text
)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_project uuid; v_status public.finance_invoice_status; v_rem numeric; v_id uuid;
begin
  select project_id, status into v_project, v_status from public.finance_invoices where id = p_invoice for update;
  if v_project is null then raise exception 'Invoice not found'; end if;
  if not public.has_project_permission(v_project, 'finance.payment', 'create') then
    raise exception 'Not authorized to raise payment requests';
  end if;
  if v_status <> 'approved' then raise exception 'Only an approved invoice can be paid'; end if;
  v_rem := public.invoice_remaining(p_invoice);
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount to pay'; end if;
  if p_amount > v_rem then raise exception 'That is more than the % remaining on this invoice', v_rem; end if;

  insert into public.finance_payment_requests (project_id, invoice_id, amount, priority, notes)
  values (v_project, p_invoice, p_amount,
          case when lower(coalesce(p_priority, '')) in ('low','medium','high') then lower(p_priority) else 'medium' end,
          nullif(trim(p_notes), ''))
  returning id into v_id;

  update public.finance_invoices
     set requested_amount = coalesce(requested_amount, 0) + p_amount
   where id = p_invoice;
  return v_id;
end;
$$;

create or replace function public.mark_payment_paid(p_req uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_project uuid; v_status public.finance_payment_status;
begin
  select project_id, status into v_project, v_status from public.finance_payment_requests where id = p_req for update;
  if v_project is null then raise exception 'Request not found'; end if;
  if not public.has_project_permission(v_project, 'finance.payment', 'issue') then
    raise exception 'Not authorized to mark payments paid (Accounts)';
  end if;
  if v_status <> 'approved' then raise exception 'The request must be approved before it is paid'; end if;
  update public.finance_payment_requests
     set status = 'paid', paid_by = auth.uid(), paid_at = now()
   where id = p_req;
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
  if v_approved is null then raise exception 'The advance must be approved first'; end if;
  if v_paid is not null then raise exception 'This advance is already paid'; end if;
  update public.procurement_orders
     set advance_paid_by = auth.uid(), advance_paid_at = now()
   where id = p_order;
end;
$$;

create or replace function public.mark_retention_paid(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_project uuid; v_status public.finance_retention_status; v_due date; v_early timestamptz;
begin
  select project_id, status, due_date, early_approved_at
    into v_project, v_status, v_due, v_early
  from public.finance_retention where id = p_id for update;
  if v_project is null then raise exception 'Retention entry not found'; end if;
  if not public.has_project_permission(v_project, 'finance.retention', 'issue') then
    raise exception 'Not authorized to pay retention (Accounts)';
  end if;
  if v_status <> 'held' then raise exception 'This retention is already paid'; end if;
  if v_due > current_date and v_early is null then
    raise exception 'This retention is not due until % (needs an approved early release)', v_due;
  end if;
  update public.finance_retention set status = 'paid', paid_by = auth.uid(), paid_at = now() where id = p_id;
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

-- ── 3. A click never carries over to the next stage ──────────────────────────
create or replace function public.approval_decide(p_request uuid, p_approve boolean, p_note text)
returns text
language plpgsql security definer set search_path = public
as $$
declare
  r          public.approval_requests;
  v_reason   text;
  v_done     text;
  v_note     text := nullif(trim(coalesce(p_note, '')), '');
  v_override boolean;
  v_label    text;
  v_seen     int;
  v_seen_status text;
  v_decision text := case when p_approve then 'approved' else 'rejected' end;
begin
  select a.current, a.status into v_seen, v_seen_status from public.approval_requests a where a.id = p_request;
  select * into r from public.approval_requests where id = p_request for update;
  if not found then raise exception 'Approval not found'; end if;
  -- Someone else decided this stage while we waited: never carry this click
  -- over to the next one.
  if r.current is distinct from v_seen or r.status is distinct from v_seen_status then
    raise exception 'This has already moved on — refresh the page';
  end if;
  v_reason := public.approval_block_reason(p_request);
  if v_reason is not null then raise exception '%', v_reason; end if;

  -- Did they satisfy the stage themselves, or step in as an administrator?
  v_override := (select b.reason from public.approval_stage_block(p_request) b) is not null;
  v_label := r.stages -> r.current ->> 'label';

  insert into public.approval_decisions
    (request_id, stage_index, stage_label, decided_by, decision, note, is_override)
  values (p_request, r.current, v_label, auth.uid(), v_decision, v_note, v_override);

  if v_override then
    insert into public.audit_log
      (actor_id, actor_email, actor_name, action, summary, metadata, department_id)
    select auth.uid(), p.email, p.full_name, 'approval.override',
           'Administrator override: ' || v_decision || ' "' || v_label || '"',
           jsonb_build_object('flow', r.flow_id, 'itemId', r.item_id,
                              'stage', v_label, 'decision', v_decision),
           (select pr.department_id from public.projects pr where pr.id = r.project_id)
      from public.profiles p where p.id = auth.uid();
  end if;

  if not p_approve then
    v_done := 'rejected';
  elsif r.current + 1 >= jsonb_array_length(r.stages) then
    v_done := 'approved';
  else
    update public.approval_requests set current = current + 1 where id = p_request;
    return 'pending';
  end if;

  update public.approval_requests set status = v_done where id = p_request;
  perform public.approval_finish(r.flow_id, r.item_id, v_done, v_note);
  return v_done;
end;
$$;

-- ── 4. Approval states can't be written by hand ──────────────────────────────
-- Runs as the caller on purpose: inside the approval functions current_user is
-- the database owner, in a direct call from the app or API it is 'authenticated'.
create or replace function public.guard_direct_status()
returns trigger
language plpgsql set search_path = public
as $$
declare v_ok boolean := true;
begin
  if current_user not in ('authenticated', 'anon') then return new; end if;

  if tg_table_name = 'procurement_vendors' then
    if tg_op = 'INSERT' then
      v_ok := new.status = 'draft' and new.approved_by is null and new.approved_at is null;
    else
      v_ok := new.status = old.status and new.active = old.active
        and new.approved_by is not distinct from old.approved_by
        and new.approved_at is not distinct from old.approved_at;
    end if;

  elsif tg_table_name = 'project_briefs' then
    if tg_op = 'INSERT' then
      v_ok := new.status = 'in_progress' and new.revision_state is null
        and new.approved_by is null and new.approved_at is null;
    else
      -- The screens' one move: sending a brief for review.
      v_ok := (new.status = old.status or (old.status = 'in_progress' and new.status = 'in_review'))
        and new.revision_state is not distinct from old.revision_state
        and new.approved_by is not distinct from old.approved_by
        and new.approved_at is not distinct from old.approved_at;
    end if;

  elsif tg_table_name = 'procurement_budgets' then
    if tg_op = 'INSERT' then
      v_ok := new.status = 'draft' and new.approved_by is null and new.released_at is null and new.submitted_at is null;
    else
      v_ok := new.status = old.status
        and new.approved_by is not distinct from old.approved_by
        and new.released_at is not distinct from old.released_at
        and new.submitted_at is not distinct from old.submitted_at;
    end if;

  elsif tg_table_name = 'project_change_requests' then
    v_ok := new.status = 'open' and new.decided_by is null and new.decided_at is null;

  elsif tg_table_name = 'projects' then
    if tg_op = 'INSERT' then
      v_ok := new.status = 'draft' and new.phase = 'concept'
        and new.frozen_at is null and new.finalised_at is null;
    else
      -- The first brief starts the project; finalising needs an approved brief
      -- (who may finalise is guard_project_governance's job).
      v_ok := new.status = old.status
        or (old.status = 'draft' and new.status = 'brief_in_progress')
        or (old.status = 'brief_approved' and new.status = 'finalised');
    end if;
  end if;

  if not v_ok then
    raise exception 'This can only change through its approval';
  end if;
  return new;
end;
$$;

drop trigger if exists procurement_vendors_guard_status on public.procurement_vendors;
create trigger procurement_vendors_guard_status
  before insert or update on public.procurement_vendors
  for each row execute function public.guard_direct_status();

drop trigger if exists project_briefs_guard_status on public.project_briefs;
create trigger project_briefs_guard_status
  before insert or update on public.project_briefs
  for each row execute function public.guard_direct_status();

drop trigger if exists procurement_budgets_guard_status on public.procurement_budgets;
create trigger procurement_budgets_guard_status
  before insert or update on public.procurement_budgets
  for each row execute function public.guard_direct_status();

drop trigger if exists project_change_requests_guard_status on public.project_change_requests;
create trigger project_change_requests_guard_status
  before insert or update on public.project_change_requests
  for each row execute function public.guard_direct_status();

drop trigger if exists projects_guard_status on public.projects;
create trigger projects_guard_status
  before insert or update on public.projects
  for each row execute function public.guard_direct_status();
