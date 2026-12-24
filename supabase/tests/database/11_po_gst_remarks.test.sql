-- GST on a PO follows the two states, and Procurement writes the remarks (0122).
begin;
\ir _helpers.psql
select plan(16);
select tests.person('buyer', tests.role('T Buyer', array['project:read', 'procurement.order:read', 'procurement.order:issue', 'procurement.order:update']));
select tests.person('viewer', tests.role('T Viewer', array['project:read', 'procurement.order:read']));
select tests.person('approver', tests.role('T Approver'));
select tests.person('outsider');
insert into public.team_members (department_id, user_id) select id, tests.uid('buyer') from public.departments where key = 'procurement';
select tests.stages('order', array[(select role_id from public.profiles where id = tests.uid('approver'))]);
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
create function pg_temp.gst() returns text language sql stable as $$
  select concat_ws('/', base::numeric(12,2), cgst::numeric(12,2), sgst::numeric(12,2), igst::numeric(12,2), tax::numeric(12,2), coalesce(gst_kind, 'unknown'))
  from public.list_po_tracker() where id = pg_temp.v('po') $$;
insert into t values ('project', tests.project('Tower A')), ('vendor', tests.vendor());
update public.procurement_vendors set gst = '29ABCDE1234F1Z5' where id = pg_temp.v('vendor');
insert into t values ('line', tests.budget_line(pg_temp.v('project'), 100));
insert into t values ('il', tests.intent_line(pg_temp.v('project'), pg_temp.v('line'), 3));
insert into t values ('branch', tests.branch()), ('intent', tests.intent_of(pg_temp.v('il')));

select tests.login('buyer');
select throws_ok(format('select public.create_orders_from_intent(%L, %L, %L, null)', pg_temp.v('intent'),
  jsonb_build_array(jsonb_build_object('intent_line_id', pg_temp.v('il'), 'vendor_id', pg_temp.v('vendor'), 'rate', 90, 'gst_pct', 18)), '[]'),
  'Choose the billing branch', 'a PO needs its billing branch');
select throws_ok(format('select public.create_orders_from_intent(%L, %L, %L, %L)', pg_temp.v('intent'),
  jsonb_build_array(jsonb_build_object('intent_line_id', pg_temp.v('il'), 'vendor_id', pg_temp.v('vendor'), 'rate', 90)),
  jsonb_build_array(jsonb_build_object('vendor_id', pg_temp.v('vendor'), 'support_file', 'x')), pg_temp.v('branch')),
  'Enter a GST rate from 0 to 100 on every line', 'and a GST rate on every item');
select tests.logout();
insert into t values ('po', tests.draft_po('buyer', pg_temp.v('il'), pg_temp.v('vendor'), 33.35));
insert into t select 'ol', tests.order_line(pg_temp.v('po'));

select tests.login('buyer');
select is(pg_temp.gst(), '100.05/9.00/9.00/0.00/18.00/intra', 'the same state is CGST and SGST, equal halves');
select tests.logout();
update public.procurement_vendors set gst = '33ABCDE1234F1Z5' where id = pg_temp.v('vendor');
select tests.login('buyer');
select is(pg_temp.gst(), '100.05/0.00/0.00/18.01/18.01/inter', 'another state is IGST');
select tests.logout();
update public.procurement_orders set billing_branch_id = null where id = pg_temp.v('po');
select tests.login('buyer');
select is(pg_temp.gst(), '100.05/0.00/0.00/0.00/18.01/unknown', 'with no branch the tax is known but not split');

-- ── Correcting a rate ────────────────────────────────────────────────────────
select tests.logout();
select tests.approve('order', pg_temp.v('po'), array['approver']);
select tests.login('buyer');
select lives_ok(format('select public.set_order_line_gst(%L, 5)', pg_temp.v('ol')), 'the buyer corrects a rate on a draft');
select is((select approval_status from public.list_po_tracker() where id = pg_temp.v('po')), 'pending', 'which sends it back for approval');
select throws_like(format('select public.set_order_line_gst(%L, 101)', pg_temp.v('ol')), '%0 to 100%', 'a rate over 100 is refused');
select tests.logout();
select tests.approve('order', pg_temp.v('po'), array['approver']);
select tests.login('buyer');
select public.release_order(pg_temp.v('po'));
select throws_ok(format('select public.set_order_line_gst(%L, 18)', pg_temp.v('ol')), 'Open an amendment first', 'a released PO''s rate is fixed');
select public.start_amendment(pg_temp.v('po'), 'GST');
select public.set_order_line_gst(pg_temp.v('ol'), 28);
select public.cancel_amendment(pg_temp.v('po'));
select is((select gst_pct from public.get_order_lines(pg_temp.v('po'))), 5::numeric, 'undoing an amendment restores it');

-- ── Remarks ──────────────────────────────────────────────────────────────────
select lives_ok(format('select public.add_order_remark(%L, ''  Vendor asked for a week more  '')', pg_temp.v('po')), 'Procurement writes a remark');
select throws_ok(format('select public.add_order_remark(%L, ''  '')', pg_temp.v('po')), 'Write a remark', 'but not a blank one');
select tests.login('viewer');
select is((select last_remark from public.list_po_tracker() where id = pg_temp.v('po')), 'Vendor asked for a week more', 'others read it');
select throws_ok(format('select public.add_order_remark(%L, ''Mine'')', pg_temp.v('po')), 'Only Procurement can write remarks on a PO', 'but cannot write one');
select throws_ok(format('insert into public.procurement_order_remarks (order_id, body) values (%L, ''x'')', pg_temp.v('po')), '42501', null, 'nor go around the form');
select tests.login('outsider');
select is((select count(*)::int from public.list_order_remarks(pg_temp.v('po'))), 0, 'and someone outside the project sees none');
select tests.logout();
select * from finish();
rollback;
