-- Studio-Masons ERP — a vendor comes with its papers.
-- Run AFTER 0116_rate_above_budget.sql.
--
-- WHY
--   A vendor could be added with only a name. The owner wants the PAN card,
--   GSTIN certificate, bank proof, Aadhaar and MSME certificate collected, with
--   their details, before the vendor goes for approval.
--
-- THE RULES (owner, 24 Dec 2026)
--   * Always: PAN, GSTIN, bank details, and a file for each.
--   * Aadhaar: only when one individual owns the business. Only the last four
--     digits are kept, and the form asks for a masked copy.
--   * MSME: the certificate and its number, or a tick that there is none.
--   * Only people who approve vendors and Finance people who make payments can
--     open the files or see the Aadhaar and bank details. Whoever adds the
--     vendor can replace them but not read them back.
--   * Once a vendor is approved, only someone who may approve vendors can change
--     its papers, PAN, GSTIN or ownership: a new bank account is where the money
--     goes.
--
-- HOW
--   Vendors are now written only through save_vendor(), so none of this can be
--   skipped by calling the table directly. The private details sit in their own
--   tables, because everyone who can see vendors can read procurement_vendors.

-- ── 1. Where it is kept ──────────────────────────────────────────────────────
alter table public.procurement_vendors
  add column if not exists ownership text
    check (ownership in ('proprietorship', 'partnership', 'llp', 'company', 'other'));

create table if not exists public.procurement_vendor_private (
  vendor_id       uuid primary key references public.procurement_vendors (id) on delete cascade,
  aadhaar_last4   text check (aadhaar_last4 ~ '^[0-9]{4}$'),
  no_msme         boolean not null default false,
  msme_number     text,
  bank_holder     text,
  bank_name       text,
  bank_account_no text,
  bank_ifsc       text,
  updated_at      timestamptz not null default now(),
  updated_by      uuid references public.profiles (id) on delete set null
);

create table if not exists public.procurement_vendor_files (
  vendor_id    uuid not null references public.procurement_vendors (id) on delete cascade,
  kind         text not null check (kind in ('pan', 'gst', 'bank', 'aadhaar', 'msme')),
  name         text not null,
  storage_path text not null unique,
  uploaded_by  uuid references public.profiles (id) on delete set null,
  uploaded_at  timestamptz not null default now(),
  primary key (vendor_id, kind)
);

insert into storage.buckets (id, name, public)
values ('vendor-docs', 'vendor-docs', false)
on conflict (id) do nothing;

-- ── 2. Who may see it ────────────────────────────────────────────────────────
create or replace function public.can_see_vendor_papers(p_vendor uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select auth.uid() is not null and (
    -- Approves vendors: by tick, or by holding a role on the vendor flow.
    public.has_permission('procurement.vendor', 'approve')
    or exists (
      select 1 from public.approval_stages s
      where s.flow_id = 'vendor' and s.role_id is not null and (
        exists (select 1 from public.profiles p where p.id = auth.uid() and p.role_id = s.role_id)
        or exists (select 1 from public.project_members m where m.user_id = auth.uid() and m.role_id = s.role_id)
        or exists (select 1 from public.team_members tm
                   where tm.user_id = auth.uid() and tm.all_projects and tm.all_projects_role_id = s.role_id)))
    -- Or this vendor is waiting on them right now (a department lead's stage).
    or exists (
      select 1 from public.approval_requests a
      cross join lateral public.approval_stage_block(a.id) b
      where a.flow_id = 'vendor' and a.item_id = p_vendor and a.status = 'pending' and b.reason is null)
    -- Makes payments.
    or public.has_permission_anywhere('finance.payment', 'issue')
    or public.has_permission_anywhere('finance.advance', 'issue')
    or public.has_permission_anywhere('finance.retention', 'issue')
  );
$$;
revoke execute on function public.can_see_vendor_papers(uuid) from public, anon;
grant execute on function public.can_see_vendor_papers(uuid) to authenticated;

alter table public.procurement_vendor_private enable row level security;
alter table public.procurement_vendor_files enable row level security;

drop policy if exists "vendor_private_select" on public.procurement_vendor_private;
create policy "vendor_private_select" on public.procurement_vendor_private
  for select using (public.can_see_vendor_papers(vendor_id));
drop policy if exists "vendor_files_select" on public.procurement_vendor_files;
create policy "vendor_files_select" on public.procurement_vendor_files
  for select using (public.can_see_vendor_papers(vendor_id));

revoke all on public.procurement_vendor_private, public.procurement_vendor_files from anon, authenticated;
grant select on public.procurement_vendor_private, public.procurement_vendor_files to authenticated;
grant all on public.procurement_vendor_private, public.procurement_vendor_files to service_role;

-- ── 3. The one way a vendor is written ───────────────────────────────────────
drop policy if exists "procurement_vendors_insert" on public.procurement_vendors;
drop policy if exists "procurement_vendors_update" on public.procurement_vendors;
revoke insert, update on public.procurement_vendors from anon, authenticated;

-- p_input: the form's fields. A blank Aadhaar, MSME or bank field on an edit
-- means "keep what is saved", since the person editing may not be shown it.
-- p_files: {"pan": {"path": …, "name": …}, …}, already stored in vendor-docs.
-- Returns the vendor and the files that were replaced, for the app to delete.
create or replace function public.save_vendor(p_vendor uuid, p_input jsonb, p_files jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  f         jsonb := coalesce(p_files, '{}'::jsonb);
  v_id      uuid := p_vendor;
  v_old     public.procurement_vendors;
  x         public.procurement_vendor_private;
  v_name    text := nullif(trim(p_input ->> 'name'), '');
  v_owner   text := nullif(trim(p_input ->> 'ownership'), '');
  v_pan     text := nullif(upper(regexp_replace(coalesce(p_input ->> 'pan', ''), '\s', '', 'g')), '');
  v_gst     text := nullif(upper(regexp_replace(coalesce(p_input ->> 'gst', ''), '\s', '', 'g')), '');
  v_aadhaar text := nullif(trim(p_input ->> 'aadhaar_last4'), '');
  v_no_msme boolean := coalesce((p_input ->> 'no_msme')::boolean, false);
  v_msme    text := nullif(upper(regexp_replace(coalesce(p_input ->> 'msme_number', ''), '\s', '', 'g')), '');
  v_holder  text := nullif(trim(p_input ->> 'bank_holder'), '');
  v_bank    text := nullif(trim(p_input ->> 'bank_name'), '');
  v_acc     text := nullif(regexp_replace(coalesce(p_input ->> 'bank_account_no', ''), '\s', '', 'g'), '');
  v_ifsc    text := nullif(upper(regexp_replace(coalesce(p_input ->> 'bank_ifsc', ''), '\s', '', 'g')), '');
  v_new_bank boolean := coalesce(v_holder, v_bank, v_acc, v_ifsc) is not null;
  v_have    text[];
  v_gone    text[] := '{}';
  v_locked  boolean := false;
  k         text;
begin
  if p_vendor is null then
    if not public.has_permission('procurement.vendor', 'create') then
      raise exception 'Not authorized to add vendors';
    end if;
  else
    if not (public.has_permission('procurement.vendor', 'update')
            or public.has_permission('procurement.vendor', 'approve')) then
      raise exception 'Not authorized to edit vendors';
    end if;
    select * into v_old from public.procurement_vendors where id = p_vendor for update;
    if not found then raise exception 'Vendor not found'; end if;
    select * into x from public.procurement_vendor_private where vendor_id = p_vendor;
    v_locked := v_old.status = 'approved' and not public.has_permission('procurement.vendor', 'approve');
  end if;

  if v_name is null then raise exception 'Enter a vendor name.'; end if;

  if v_locked then
    if v_owner is distinct from v_old.ownership or v_pan is distinct from v_old.pan or v_gst is distinct from v_old.gst
       or f <> '{}'::jsonb or v_new_bank or v_aadhaar is not null or v_msme is not null
       or (p_input ? 'no_msme' and v_no_msme is distinct from coalesce(x.no_msme, false)) then
      raise exception 'This vendor is approved. Only someone who approves vendors can change its documents, PAN, GSTIN, ownership or bank details.';
    end if;
  else
    -- Files: only the known kinds, and only ones really in the vendor store.
    for k in select jsonb_object_keys(f) loop
      if k not in ('pan', 'gst', 'bank', 'aadhaar', 'msme') then raise exception 'Unknown document "%"', k; end if;
      if not exists (select 1 from storage.objects o where o.bucket_id = 'vendor-docs' and o.name = f -> k ->> 'path') then
        raise exception 'A document did not finish uploading. Choose it again.';
      end if;
    end loop;
    select coalesce(array_agg(kind), '{}') into v_have from public.procurement_vendor_files where vendor_id = p_vendor;
    v_have := v_have || array(select jsonb_object_keys(f));

    if v_owner is null then raise exception 'Choose who owns the business.'; end if;

    if v_pan is null or v_pan !~ '^[A-Z]{5}[0-9]{4}[A-Z]$' then raise exception 'Enter a valid PAN, like ABCDE1234F.'; end if;
    if not 'pan' = any (v_have) then raise exception 'Attach the PAN card.'; end if;

    if v_gst is null or v_gst !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][0-9A-Z]{3}$' then
      raise exception 'Enter a valid GSTIN, like 29ABCDE1234F1Z5.';
    end if;
    if substr(v_gst, 3, 10) <> v_pan then raise exception 'The GSTIN does not contain this PAN. Check both numbers.'; end if;
    if not 'gst' = any (v_have) then raise exception 'Attach the GSTIN certificate.'; end if;

    if v_new_bank then
      if v_holder is null or v_bank is null or v_acc is null or v_ifsc is null then
        raise exception 'Fill in all four bank details.';
      end if;
      if v_acc !~ '^[0-9]{9,18}$' then raise exception 'Enter a valid bank account number (9 to 18 digits).'; end if;
      if v_ifsc !~ '^[A-Z]{4}0[A-Z0-9]{6}$' then raise exception 'Enter a valid IFSC, like HDFC0001234.'; end if;
      if not f ? 'bank' then raise exception 'Attach the cancelled cheque or cheque book page for this bank account.'; end if;
      x.bank_holder := v_holder; x.bank_name := v_bank; x.bank_account_no := v_acc; x.bank_ifsc := v_ifsc;
    elsif x.bank_account_no is null then
      raise exception 'Fill in all four bank details.';
    end if;

    if v_owner = 'proprietorship' then
      if v_aadhaar is not null and v_aadhaar !~ '^[0-9]{4}$' then raise exception 'Enter only the last 4 digits of the Aadhaar number.'; end if;
      x.aadhaar_last4 := coalesce(v_aadhaar, x.aadhaar_last4);
      if x.aadhaar_last4 is null then raise exception 'Enter only the last 4 digits of the Aadhaar number.'; end if;
      if not 'aadhaar' = any (v_have) then raise exception 'Attach the owner''s Aadhaar (masked copy).'; end if;
    else
      -- Not needed, so not kept.
      x.aadhaar_last4 := null;
      f := f - 'aadhaar';
    end if;

    if v_no_msme then
      x.msme_number := null;
      f := f - 'msme';
    else
      x.msme_number := coalesce(v_msme, x.msme_number);
      if x.msme_number is null or x.msme_number !~ '^UDYAM-[A-Z]{2}-[0-9]{2}-[0-9]{7}$' then
        raise exception 'Enter the MSME (Udyam) number, like UDYAM-KR-03-0012345, or tick that there is no certificate.';
      end if;
      if not 'msme' = any (v_have) then raise exception 'Attach the MSME certificate, or tick that there is none.'; end if;
    end if;
  end if;

  if v_id is null then
    insert into public.procurement_vendors (name, type, created_by)
    values (v_name, coalesce(nullif(p_input ->> 'type', ''), 'supplier')::public.procurement_vendor_type, auth.uid())
    returning id into v_id;
  end if;
  update public.procurement_vendors
     set name = v_name,
         type = coalesce(nullif(p_input ->> 'type', '')::public.procurement_vendor_type, type),
         trade = nullif(trim(p_input ->> 'trade'), ''),
         contact_name = nullif(trim(p_input ->> 'contact_name'), ''),
         contact_phone = nullif(trim(p_input ->> 'contact_phone'), ''),
         contact_email = nullif(trim(p_input ->> 'contact_email'), ''),
         address = nullif(trim(p_input ->> 'address'), ''),
         gst = v_gst, pan = v_pan, ownership = v_owner, updated_at = now()
   where id = v_id;

  if not v_locked then
    insert into public.procurement_vendor_private as p
      (vendor_id, aadhaar_last4, no_msme, msme_number, bank_holder, bank_name, bank_account_no, bank_ifsc, updated_by)
    values (v_id, x.aadhaar_last4, v_no_msme, x.msme_number, x.bank_holder, x.bank_name, x.bank_account_no, x.bank_ifsc, auth.uid())
    on conflict (vendor_id) do update
      set aadhaar_last4 = excluded.aadhaar_last4, no_msme = excluded.no_msme, msme_number = excluded.msme_number,
          bank_holder = excluded.bank_holder, bank_name = excluded.bank_name,
          bank_account_no = excluded.bank_account_no, bank_ifsc = excluded.bank_ifsc,
          updated_by = excluded.updated_by, updated_at = now();

    with gone as (
      delete from public.procurement_vendor_files
      where vendor_id = v_id
        and (f ? kind or (kind = 'aadhaar' and v_owner <> 'proprietorship') or (kind = 'msme' and v_no_msme))
      returning storage_path)
    select coalesce(array_agg(storage_path), '{}') into v_gone from gone;

    insert into public.procurement_vendor_files (vendor_id, kind, name, storage_path, uploaded_by)
    select v_id, e.key, coalesce(nullif(trim(e.value ->> 'name'), ''), 'document'), e.value ->> 'path', auth.uid()
    from jsonb_each(f) e;
  end if;

  -- What was sent but turned out not to be needed goes too.
  return jsonb_build_object('id', v_id, 'remove', to_jsonb(v_gone || array(
    select e.value ->> 'path' from jsonb_each(coalesce(p_files, '{}'::jsonb)) e where not f ? e.key)));
end;
$$;
revoke execute on function public.save_vendor(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.save_vendor(uuid, jsonb, jsonb) to authenticated;

-- ── 4. Reading them, from the vendor or from what is being paid ──────────────
create or replace function public.vendor_papers(p_kind text, p_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare v_vendor uuid; r jsonb;
begin
  v_vendor := case p_kind
    when 'vendor' then p_id
    when 'order' then (select o.vendor_id from public.procurement_orders o where o.id = p_id)
    when 'payment' then (select i.vendor_id from public.finance_payment_requests q
                         join public.finance_invoices i on i.id = q.invoice_id where q.id = p_id)
    when 'retention' then (select i.vendor_id from public.finance_retention q
                           join public.finance_invoices i on i.id = q.invoice_id where q.id = p_id)
  end;
  if v_vendor is null or not public.can_see_vendor_papers(v_vendor) then
    raise exception 'You can''t open this vendor''s documents.';
  end if;
  select jsonb_build_object(
           'vendor_id', v.id, 'name', v.name, 'ownership', v.ownership, 'pan', v.pan, 'gst', v.gst,
           'aadhaar_last4', x.aadhaar_last4, 'no_msme', coalesce(x.no_msme, false), 'msme_number', x.msme_number,
           'bank_holder', x.bank_holder, 'bank_name', x.bank_name,
           'bank_account_no', x.bank_account_no, 'bank_ifsc', x.bank_ifsc,
           'files', coalesce((select jsonb_object_agg(d.kind, d.name)
                              from public.procurement_vendor_files d where d.vendor_id = v.id), '{}'::jsonb))
    into r
  from public.procurement_vendors v
  left join public.procurement_vendor_private x on x.vendor_id = v.id
  where v.id = v_vendor;
  return r;
end;
$$;
revoke execute on function public.vendor_papers(text, uuid) from public, anon;
grant execute on function public.vendor_papers(text, uuid) to authenticated;

-- ── 5. The directory says which papers are on file ───────────────────────────
drop function if exists public.list_vendors();
create function public.list_vendors()
returns table (
  id uuid, name text, type public.procurement_vendor_type, trade text,
  contact_name text, contact_phone text, contact_email text,
  address text, gst text, pan text,
  status public.procurement_vendor_status,
  approved_by uuid, approved_by_name text, approved_at timestamptz,
  created_at timestamptz,
  approval_id uuid, stage_label text, can_approve boolean,
  active boolean, projects text[],
  ownership text, papers text[], no_msme boolean, can_see_papers boolean
)
language sql stable security definer set search_path = public as $$
  select v.id, v.name, v.type, v.trade,
         v.contact_name, v.contact_phone, v.contact_email,
         v.address, v.gst, v.pan,
         v.status,
         v.approved_by, coalesce(p.full_name, p.email), v.approved_at,
         v.created_at,
         a.id,
         case when v.status = 'draft' then a.stages -> a.current ->> 'label' end,
         v.status = 'draft' and a.id is not null and public.approval_block_reason(a.id) is null,
         v.active,
         coalesce((
           select array_agg(distinct pr.name order by pr.name)
           from public.procurement_orders o
           join public.projects pr on pr.id = o.project_id
           where o.vendor_id = v.id
             and o.status::text not in ('closed', 'cancelled')
             and public.can_view_project(pr.id)
         ), '{}'),
         v.ownership,
         array(select d.kind from public.procurement_vendor_files d where d.vendor_id = v.id order by d.kind),
         coalesce(x.no_msme, false),
         public.can_see_vendor_papers(v.id)
  from public.procurement_vendors v
  left join public.procurement_vendor_private x on x.vendor_id = v.id
  left join public.approval_requests a on a.flow_id = 'vendor' and a.item_id = v.id
  left join public.profiles p on p.id = v.approved_by
  where public.has_permission('procurement.vendor', 'read')
  order by v.name;
$$;
revoke execute on function public.list_vendors() from public, anon;
grant execute on function public.list_vendors() to authenticated;
