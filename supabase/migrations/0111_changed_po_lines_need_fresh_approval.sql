-- Studio-Masons ERP — changing a PO's numbers sends it back to the first approval.
-- Run AFTER 0110_no_own_po_cancellation.sql.
--
-- WHY
--   An amended PO kept its sign-offs when a quantity or rate was changed after
--   they were given, even after the last one. It could be signed off at one price
--   and released at another. Folding an approved intent into a PO already being
--   amended had the same effect.
--
--   Separately, a new PO's approval started when the order row was inserted,
--   before its lines existed, so its amount was always 0: a stage set to "only
--   for amounts of ₹X or more" was skipped on every new PO.
--
-- WHAT THIS CHANGES
--   1. A trigger on the lines of a draft or amending PO: whenever a line is
--      added, removed, or changes quantity or rate, the approval starts again
--      from its first stage, with today's stages and the new total. The request
--      gets a new id, so an approver looking at an old page can't approve
--      numbers they haven't seen. Whoever changed the numbers counts as the
--      requester, so they can't approve their own change.
--   2. Cancelling an amendment closes its approval request.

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
     and new.rate is not distinct from old.rate then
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
revoke execute on function public.order_lines_restart_approval() from public, anon, authenticated;

drop trigger if exists procurement_order_lines_approval on public.procurement_order_lines;
create trigger procurement_order_lines_approval
  after insert or update or delete on public.procurement_order_lines
  for each row execute function public.order_lines_restart_approval();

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
               rate        = coalesce((a->>'rate')::numeric, rate)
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
