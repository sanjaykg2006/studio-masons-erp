-- Studio-Masons ERP — nobody approves the PO cancellation they asked for.
-- Run AFTER 0109_po_cap_counts_approved_invoices.sql.
--
-- WHY
--   0097 stopped people approving their own request on every approval chain, but
--   a PO cancellation is not one of those chains: it is asked for with one tick
--   (Purchase orders · Edit) and approved with another (· Approve). Anyone
--   holding both, administrators included, could cancel a live PO alone.
--
-- WHAT THIS CHANGES
--   1. approve_order_cancel refuses the person who asked.
--   2. get_order's can_approve_cancel is false for that person, so the PO page
--      says it is waiting for someone else instead of offering the buttons.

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

  update public.procurement_orders
     set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
   where id = p_order;
end;
$$;

create or replace function public.get_order(p_order uuid)
returns table (
  id uuid, po_number text, intent_id uuid, vendor_name text, vendor_trade text,
  vendor_type public.procurement_vendor_type,
  vendor_contact_name text, vendor_contact_phone text, vendor_contact_email text,
  vendor_address text, vendor_gstin text,
  status public.procurement_order_status, notes text, version_no integer,
  over_budget boolean, po_file text, acceptance_file text, support_file text,
  finance_reviewed_by uuid, finance_reviewed_name text,
  director_approved_by uuid, director_approved_name text,
  senior_bypass_by uuid, senior_bypass_name text,
  issued_at timestamptz,
  cancel_reason text, cancel_requested_by uuid, cancel_requested_name text,
  cancelled_by uuid, cancelled_name text,
  can_review boolean, can_approve boolean, can_issue boolean, can_receive boolean,
  can_amend boolean, can_cancel boolean, can_approve_cancel boolean, can_bypass boolean,
  approval_id uuid, approval_status text, stage_label text, can_decide boolean
)
language sql stable security definer set search_path = public as $$
  select o.id, o.po_number, o.intent_id,
         v.name, v.trade, v.type,
         v.contact_name, v.contact_phone, v.contact_email,
         v.address, v.gst,
         o.status, o.notes,
         o.version_no, public.order_over_budget_now(o.id),
         o.po_file, o.acceptance_file, o.support_file,
         o.finance_reviewed_by, coalesce(fp.full_name, fp.email),
         o.director_approved_by, coalesce(dp.full_name, dp.email),
         o.senior_bypass_by, coalesce(sp.full_name, sp.email),
         o.issued_at,
         o.cancel_reason, o.cancel_requested_by, coalesce(cp.full_name, cp.email),
         o.cancelled_by, coalesce(xp.full_name, xp.email),
         public.has_project_permission(o.project_id, 'procurement.order', 'review'),
         public.has_project_permission(o.project_id, 'procurement.order', 'approve'),
         public.has_project_permission(o.project_id, 'procurement.order', 'issue'),
         public.has_project_permission(o.project_id, 'procurement.receipt', 'create'),
         public.has_project_permission(o.project_id, 'procurement.order', 'update'),
         public.has_project_permission(o.project_id, 'procurement.order', 'update'),
         public.has_project_permission(o.project_id, 'procurement.order', 'approve')
           and o.cancel_requested_by is distinct from auth.uid(),
         public.has_project_permission(o.project_id, 'procurement.order', 'manage'),
         a.id, a.status,
         case when a.status = 'pending' then a.stages -> a.current ->> 'label' end,
         a.status = 'pending' and public.approval_block_reason(a.id) is null
  from public.procurement_orders o
  join public.procurement_vendors v on v.id = o.vendor_id
  left join public.approval_requests a on a.flow_id = 'order' and a.item_id = o.id
  left join public.profiles fp on fp.id = o.finance_reviewed_by
  left join public.profiles dp on dp.id = o.director_approved_by
  left join public.profiles sp on sp.id = o.senior_bypass_by
  left join public.profiles cp on cp.id = o.cancel_requested_by
  left join public.profiles xp on xp.id = o.cancelled_by
  where o.id = p_order
    and public.has_project_permission(o.project_id, 'procurement.order', 'read');
$$;
