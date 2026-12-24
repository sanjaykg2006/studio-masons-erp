-- "Waiting for you" (0112): whoever holds a stage can see that item and decide
-- it, with no other permission; nobody else sees it, and it goes once decided.
begin;
\ir _helpers.psql
select plan(20);

-- ── Setup ────────────────────────────────────────────────────────────────────
select tests.person('director', tests.role('T Director'));       -- no ticks at all
select tests.person('cofounder', tests.role('T Co-Founder'));    -- no ticks at all
select tests.person('admin', tests.role('T Admin', array['*:read', '*:update']));
select tests.person('buyer', tests.role('T Buyer', array['procurement.vendor:read', 'procurement.vendor:create']));
select tests.person('staff', tests.role('T Staff'));
create function pg_temp.role_of(p_key text) returns uuid language sql stable as $$
  select role_id from public.profiles where id = tests.uid(p_key) $$;
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
create function pg_temp.field(p_item uuid, p_label text) returns text language sql stable as $$
  select f ->> 'value' from public.my_waiting_approvals() w, jsonb_array_elements(w.details -> 'fields') f
  where w.item_id = p_item and f ->> 'label' = p_label $$;
create function pg_temp.sees(p_item uuid) returns boolean language sql stable as $$
  select exists (select 1 from public.my_waiting_approvals() where item_id = p_item) $$;

select tests.stages('vendor', array[pg_temp.role_of('director')]);
select tests.stages('retention_early', array[pg_temp.role_of('cofounder')]);
select tests.stages('order', array[pg_temp.role_of('cofounder'), pg_temp.role_of('director')]);
select tests.stages('pettycash', array[pg_temp.role_of('cofounder')]);

insert into t values ('project', tests.project('Tower A'));
insert into public.procurement_vendors (name, gst, created_by) values ('New Steel Co', '33ABCDE1234F1Z5', tests.uid('buyer'));
insert into t select 'vendor', id from public.procurement_vendors where name = 'New Steel Co';
-- Raise a request directly where adding the item didn't already.
select public.approval_start('vendor', pg_temp.v('vendor'), tests.uid('buyer'), null, null);

insert into t values ('old_vendor', tests.vendor());
insert into t values ('po', tests.issued_po(pg_temp.v('project'), pg_temp.v('old_vendor'), 10, 100));
with i as (
  insert into public.finance_invoices (project_id, order_id, vendor_id, invoice_no, vendor_invoice_no,
                                       vendor_invoice_date, status, base_value, amount_total, amount_payable)
  values (pg_temp.v('project'), pg_temp.v('po'), pg_temp.v('old_vendor'), 'SM-INV-T1', 'V-1', current_date,
          'approved', 1000, 1180, 1130) returning id)
insert into t select 'invoice', id from i;
with r as (
  insert into public.finance_retention (project_id, invoice_id, amount, due_date, early_requested_by, early_requested_at)
  values (pg_temp.v('project'), pg_temp.v('invoice'), 50, current_date + 300, tests.uid('buyer'), now()) returning id)
insert into t select 'retention', id from r;
select public.approval_start('retention_early', pg_temp.v('retention'), tests.uid('buyer'), pg_temp.v('project'), 50);

insert into t values ('order', tests.issued_po(pg_temp.v('project'), pg_temp.v('old_vendor'), 4, 250));
update public.procurement_orders set status = 'draft' where id = pg_temp.v('order');
select public.approval_start('order', pg_temp.v('order'), tests.uid('buyer'), pg_temp.v('project'), 1000);

-- ── A Director with no vendor permission ─────────────────────────────────────
select tests.login('director');
select is((select count(*)::int from public.list_vendors()), 0, 'the Director cannot open the vendor list');
select is(pg_temp.field(pg_temp.v('vendor'), 'Vendor'), 'New Steel Co', 'but sees the vendor waiting on them');
select is(pg_temp.field(pg_temp.v('vendor'), 'GSTIN'), '33ABCDE1234F1Z5', 'with the details to decide on');
select is((select (details ->> 'can_open')::boolean from public.my_waiting_approvals() where item_id = pg_temp.v('vendor')),
          false, 'and is not offered a page they cannot open');
select ok(not pg_temp.sees(pg_temp.v('retention')), 'items waiting on another role are not shown');
select ok(not pg_temp.sees(pg_temp.v('order')), 'nor an item that has not reached their stage yet');
select is((select waiting from public.my_approvals_nav()), 1, 'the sidebar count matches');
select is(public.approval_decide(tests.request('vendor', pg_temp.v('vendor')), true, null), 'approved',
          'they can approve it');
select ok(not pg_temp.sees(pg_temp.v('vendor')), 'and it leaves their list');
select is((select is_approver from public.my_approvals_nav()), true, 'the link stays for someone who approves things');

-- ── A Co-Founder with no project access ──────────────────────────────────────
select tests.login('cofounder');
select is((select count(*)::int from public.list_project_retention(pg_temp.v('project'))), 0,
          'the Co-Founder cannot open the project''s retention');
select is(pg_temp.field(pg_temp.v('retention'), 'Release')::numeric, 50::numeric, 'but sees the early release waiting on them');
select is((select jsonb_array_length(details -> 'lines') from public.my_waiting_approvals() where item_id = pg_temp.v('order')),
          1, 'a PO comes with its lines');
select is(public.approval_decide(tests.request('order', pg_temp.v('order')), true, null), 'pending', 'they give the PO''s first stage');
select ok(not pg_temp.sees(pg_temp.v('order')), 'which then leaves their list');
select tests.login('director');
select ok(pg_temp.sees(pg_temp.v('order')), 'and reaches the next approver''s');

-- ── Everyone else ────────────────────────────────────────────────────────────
select tests.login('cofounder');
insert into t values ('own', public.create_pettycash(null, null, 'expense', 100, 'My own', current_date, 'test/bill.pdf'));
select ok(not pg_temp.sees(pg_temp.v('own')), 'your own request never waits on you');
select tests.login('admin');
select is((select count(*)::int from public.my_waiting_approvals()), 0,
          'an administrator sees only what their own roles are asked for');
select tests.login('staff');
select is((select row(is_approver, waiting)::text from public.my_approvals_nav()), '(f,0)',
          'someone who approves nothing gets no link');
select throws_ok(format('select public.approval_item_details(%L, %L)', 'retention_early', pg_temp.v('retention')),
  '42501', null, 'and nobody can read an item''s details directly');
select tests.logout();

select * from finish();
rollback;
