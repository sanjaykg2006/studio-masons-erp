-- Studio-Masons ERP — an administrator's late click never lands on the next stage.
-- Run AFTER 0114_full_test_run_fixes.sql.
--
-- WHY
--   0114 stops two clicks that overlap. When an administrator's click arrives a
--   moment AFTER the proper approver's, the item is already on its next stage,
--   which an administrator may also give as an override — so one page could
--   approve a stage nobody had looked at.
--
-- WHAT THIS CHANGES
--   Only for an administrator's override: within 15 seconds of someone else's
--   decision on the same item it is refused, with a message to refresh. The
--   stage's own approver is never held up.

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

  -- An administrator stepping in seconds after someone else decided is almost
  -- always answering the stage that person just gave, on a page not yet refreshed.
  if v_override and exists (
    select 1 from public.approval_decisions d
    where d.request_id = p_request and d.decided_by <> auth.uid()
      and d.decided_at > clock_timestamp() - interval '15 seconds'
  ) then
    raise exception 'This has just moved on to "%" — refresh the page', v_label;
  end if;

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
