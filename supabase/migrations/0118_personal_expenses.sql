-- Studio-Masons ERP — petty cash is for Directors; everyone files personal expenses.
-- Run AFTER 0117_vendor_documents.sql.
--
-- THE RULES (owner, 24 Dec 2026)
--   * Petty cash is filed by Directors only. It is a tick on job titles (Petty
--     Cash · File), and full access does not stand in for it, so an administrator
--     needs the tick too.
--   * Everyone can file a personal expense, always with its bill.
--   * Both go through the same approval stages, and Accounts pays both.
--   * No pay-by date any more. The due_date column stays, unused, so nothing
--     already recorded is lost.

-- Not used as a value below: a new one can't be until this has been committed.
alter type public.pettycash_kind add value if not exists 'expense';

-- ── 1. Who files petty cash ──────────────────────────────────────────────────
insert into public.module_settings (module_id, is_general, home)
values ('pettycash.file', true, 'company')
on conflict (module_id) do nothing;

insert into public.role_permissions (role_id, resource, action)
select id, 'pettycash.file', 'create' from public.roles where department_id is null and (key = 'director' or lower(trim(label)) = 'director')
on conflict do nothing;

create or replace function public.can_file_pettycash()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.profiles p
    join public.role_permissions rp on rp.role_id = p.role_id
    where p.id = auth.uid() and rp.resource = 'pettycash.file' and rp.action = 'create');
$$;
revoke execute on function public.can_file_pettycash() from public, anon;
grant execute on function public.can_file_pettycash() to authenticated;

-- ── 2. Filing ────────────────────────────────────────────────────────────────
drop function if exists public.create_pettycash(uuid, uuid, text, numeric, text, date, text, date);
create or replace function public.create_pettycash(
  p_project uuid, p_category uuid, p_kind text, p_amount numeric,
  p_description text, p_spent_on date, p_file text
)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_outcome text; v_file text := nullif(trim(p_file), '');
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if p_kind is null or p_kind not in ('expense', 'reimbursement', 'float') then
    raise exception 'Choose what kind of claim this is';
  end if;
  if p_kind = 'expense' then
    if v_file is null then raise exception 'Attach the bill or receipt'; end if;
  elsif not public.can_file_pettycash() then
    raise exception 'Only Directors can file petty cash. File it as a personal expense instead.';
  end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount'; end if;

  insert into public.pettycash_entries
    (project_id, category_id, kind, amount, description, spent_on, file_path)
  values (p_project, p_category, p_kind::public.pettycash_kind, p_amount,
          nullif(trim(p_description), ''), coalesce(p_spent_on, current_date), v_file)
  returning id into v_id;

  v_outcome := public.approval_start('pettycash', v_id, auth.uid(), null, p_amount);
  update public.pettycash_entries
     set status = case when v_outcome = 'approved' then 'pending_accounts' else 'pending_approval' end::public.pettycash_status
   where id = v_id;
  return v_id;
end;
$$;
revoke execute on function public.create_pettycash(uuid, uuid, text, numeric, text, date, text) from public, anon;
grant execute on function public.create_pettycash(uuid, uuid, text, numeric, text, date, text) to authenticated;

-- ── 3. What approvers are told ───────────────────────────────────────────────
update public.approval_flows set label = 'Petty cash or personal expense' where id = 'pettycash';

-- Unchanged from 0116 except the claim's type and the pay-by date.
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
               o.po_number || case when o.version_no > 1 then ' (version ' || o.version_no || ')' else '' end),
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
             jsonb_build_object('label', 'PO', 'value', o.po_number),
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
             jsonb_build_object('label', 'PO', 'value', o.po_number),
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
             jsonb_build_object('label', 'PO', 'value', o.po_number),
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
