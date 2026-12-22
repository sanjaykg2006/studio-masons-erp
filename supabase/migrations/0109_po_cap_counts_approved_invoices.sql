-- Studio-Masons ERP — the PO cap counts only invoices the Director has let through.
-- Run AFTER 0108_explicit_schema_usage.sql.
--
-- WHY
--   The cap added up EVERY invoice on a PO that wasn't rejected, including ones
--   nobody had approved. One oversized bill waiting for the Director therefore
--   marked every other bill on that PO "over PO", and a valid one could not be
--   approved without an override.
--
-- WHAT THIS CHANGES
--   1. order_invoiced_base counts only committed invoices: past the Director
--      (waiting for Accounts) or booked. accounts_approve_invoice uses it too,
--      so a waiting bill no longer blocks booking either.
--   2. invoice_over_cap asks: with the committed invoices plus THIS one, is the
--      PO value passed? Two bills that only fit one at a time are both fine
--      while they wait; approving the first flags the second.
--   3. Approving an invoice locks its PO, so two approvals at the same moment
--      can't both slip under the cap.
--   4. list_project_finance_orders also returns the vendor's and the billing
--      branch's GSTIN, so the invoice forms can warn about an unusual GST type.

create or replace function public.order_invoiced_base(p_order uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(base_value), 0)
  from public.finance_invoices
  where order_id = p_order and status in ('pending_accounts', 'approved');
$$;

create or replace function public.invoice_over_cap(p_invoice uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select i.status <> 'rejected'
     and public.order_invoiced_base(i.order_id)
         + case when i.status = 'pending_director' then i.base_value else 0 end
         > public.order_total_value(i.order_id)
  from public.finance_invoices i where i.id = p_invoice;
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
  if public.invoice_over_cap(p_invoice)
     and (select cap_bypass_at from public.finance_invoices where id = p_invoice) is null then
    raise exception 'This invoice is over the PO cap — a Director/MD must override it before approval';
  end if;
  update public.finance_invoices
     set status = 'pending_accounts', director_approved_by = auth.uid(), director_approved_at = now()
   where id = p_invoice;
end;
$$;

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
  vendor_gstin text, billing_branch_gstin text
)
language sql stable security definer set search_path = public as $$
  select o.id, o.po_number, o.vendor_id, v.name, o.status,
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
         v.gst, bb.gstin
  from public.procurement_orders o
  join public.procurement_vendors v on v.id = o.vendor_id
  left join public.billing_branches bb on bb.id = o.billing_branch_id
  left join public.approval_requests a on a.flow_id = 'advance' and a.item_id = o.id
  where o.project_id = p_project
    and o.status in ('issued', 'closed', 'amending')
    and public.has_project_permission(p_project, 'finance.advance', 'read')
  order by o.created_at desc;
$$;

grant execute on function public.list_project_finance_orders(uuid) to authenticated;
