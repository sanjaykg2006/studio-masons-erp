-- Studio-Masons ERP — raising a PO works through the API again.
-- Run AFTER 0120_one_po_number_series.sql.
--
-- Supabase refuses an UPDATE with no WHERE from the API, even inside a function,
-- so 0120's step that moves the counter on failed there. The only change is that
-- it now names the counter's one row.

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
      update public.procurement_po_counter set last_number = v_seq where only_row;
      v_made := v_made + 1;
    end if;
  end loop;

  if v_made = 0 then raise exception 'Nothing to order — these lines are already covered'; end if;
  return v_made;
end;
$$;
