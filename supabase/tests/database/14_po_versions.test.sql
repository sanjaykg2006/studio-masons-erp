-- PO versions (0126): the name, the hold while amending, and one set of papers per version.
begin;
\ir _helpers.psql
select plan(44);
select tests.person('buyer', tests.role('T Buyer', array['project:read', 'procurement.order:read', 'procurement.order:issue',
  'procurement.order:update', 'procurement.receipt:create', 'procurement.intent:create', 'procurement.intent:read']));
select tests.person('director', tests.role('T Director', array['project:read', 'procurement.order:read', 'procurement.order:approve', 'finance.invoice:read', 'finance.invoice:approve', 'finance.advance:read']));
select tests.person('accounts', tests.role('T Accounts', array['project:read', 'finance.invoice:read', 'finance.invoice:create', 'finance.invoice:review',
  'finance.advance:read', 'finance.advance:update', 'finance.advance:issue']));
create function pg_temp.role_of(p_key text) returns uuid language sql stable as $$
  select role_id from public.profiles where id = tests.uid(p_key) $$;
select tests.stages('order', array[pg_temp.role_of('director')]);
select tests.stages('invoice', array[pg_temp.role_of('director')]);
select tests.stages('advance', array[pg_temp.role_of('director')]);
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
create function pg_temp.o() returns public.procurement_orders language sql stable security definer as $$ select * from public.procurement_orders where id = (select v from t where k = 'po') $$;
create function pg_temp.receive(n numeric) returns text language sql as $$
  select format('select public.record_receipt(%L, null, '''', %L::jsonb, null, null, %L::jsonb)', pg_temp.v('po'), tests.receive(tests.order_line(pg_temp.v('po')), n), tests.grn(pg_temp.v('po'))) $$;
create function pg_temp.bill(p_no text, p_base numeric) returns text language sql as $$
  select format('select public.create_invoice(%L, %L, current_date, null, ''[{"base": %s}]''::jsonb, ''f.pdf'', null)', pg_temp.v('po'), p_no, p_base) $$;
create function pg_temp.doc(p_kind text, p_path text) returns text language sql as $$
  select format('select public.set_order_document(%L, %L, %L)', pg_temp.v('po'), p_kind, p_path) $$;
insert into t values ('project', tests.project('Tower A')), ('vendor', tests.vendor());
insert into t values ('po', tests.issued_po(pg_temp.v('project'), pg_temp.v('vendor'), 10, 100));
update public.procurement_orders set po_number = 'PO-006', acceptance_file = null, billing_branch_id = tests.branch() where id = pg_temp.v('po');

-- ── Version 1: generate once, then the letter ────────────────────────────────
select tests.login('buyer');
select throws_ok(pg_temp.doc('acceptance', 'a1.pdf'), 'Generate the PO document first', 'no acceptance letter before there is a PO to accept');
select lives_ok(pg_temp.doc('po', 'p1.pdf'), 'the generated PO document is saved');
select throws_like(pg_temp.doc('po', 'again.pdf'), 'The PO document for PO-006 is already generated%', 'and only once');
select lives_ok(pg_temp.doc('acceptance', 'a1.pdf'), 'then the acceptance letter');
select is((select po_number from public.list_project_orders(pg_temp.v('project'))), 'PO-006', 'version 1 carries no suffix');
select lives_ok(pg_temp.receive(4), 'goods come in against version 1');
select tests.login('accounts');
select lives_ok(pg_temp.bill('B-1', 300), 'an invoice too');
select lives_ok(pg_temp.bill('B-2', 100), 'and another');
select throws_like(format('select public.set_order_terms(%L, false, null, null, null)', pg_temp.v('po')), 'The PO document is already generated%', 'the printed branch cannot change under the document');
select lives_ok(format('select public.request_po_advance(%L, 200, 0)', pg_temp.v('po')), 'an advance is asked for');
select tests.logout();
insert into t select 'i1', id from public.finance_invoices where vendor_invoice_no = 'B-1';
insert into t select 'i2', id from public.finance_invoices where vendor_invoice_no = 'B-2';
update public.finance_invoices set status = 'pending_accounts' where id = pg_temp.v('i2');

-- ── Amending: on hold everywhere ─────────────────────────────────────────────
select tests.login('buyer');
select public.start_amendment(pg_temp.v('po'), 'Better rate');
select is((select po_number from public.list_project_orders(pg_temp.v('project'))), 'PO-006 (v2)', 'the PO list says which version');
select is((select on_hold from public.list_po_tracker()), 'PO-006 (v2) is being amended. It is on hold until the new version is released.', 'the tracker says it is on hold');
select is((select o.po_file is null and o.acceptance_file is null from pg_temp.o() o), true, 'the new version starts without papers');
select is((select version_no || ' ' || has_po || ' ' || has_acceptance from public.list_order_versions(pg_temp.v('po'))), '1 true true', 'version 1 keeps its own');
select throws_like(pg_temp.receive(1), 'PO-006 (v2) is being amended%', 'no goods');
select throws_ok(pg_temp.doc('po', 'p2.pdf'), 'Release PO-006 (v2) first', 'no document before release');
select tests.login('accounts');
select throws_like(pg_temp.bill('B-3', 10), 'PO-006 (v2) is being amended%', 'no invoice');
select is((select on_hold like 'PO-006 (v2) is being amended%' and po_number = 'PO-006 (v2)' from public.list_project_finance_orders(pg_temp.v('project'))), true, 'Finance sees why');
select is((select count(*)::int from public.list_project_invoices(pg_temp.v('project')) where on_hold is not null and po_number = 'PO-006 (v2)'), 2, 'on its open invoices too');
select throws_like(format('select public.accounts_approve_invoice(%L, ''[{"base": 100}]''::jsonb, 0, 0, false, 0, false, '''')', pg_temp.v('i2')), 'PO-006 (v2) is being amended%', 'no booking');
select throws_like(format('select public.pay_po_advance(%L)', pg_temp.v('po')), 'PO-006 (v2) is being amended%', 'no paying an advance');
select tests.logout();
select throws_like(format('select tests.approve(''invoice'', %L, array[''director''])', pg_temp.v('i1')), 'PO-006 (v2) is being amended%', 'no approving an invoice');
select throws_like(format('select tests.approve(''advance'', %L, array[''director''])', pg_temp.v('po')), 'PO-006 (v2) is being amended%', 'or an advance');

-- ── Undone: version 1 as it was ──────────────────────────────────────────────
select tests.login('buyer');
select public.cancel_amendment(pg_temp.v('po'));
select is((select o.version_no || ' ' || o.po_file || ' ' || o.acceptance_file from pg_temp.o() o), '1 p1.pdf a1.pdf', 'cancelling brings version 1''s papers back');
select is((select count(*)::int from public.list_order_versions(pg_temp.v('po'))), 0, 'and lists no earlier version');
select lives_ok(pg_temp.receive(1), 'and it can be used again');

-- ── Released: on hold until it has papers of its own ─────────────────────────
select public.start_amendment(pg_temp.v('po'), 'Better rate');
select public.amend_order_line(tests.order_line(pg_temp.v('po')), 10, 95);
select tests.logout();
select tests.approve('order', pg_temp.v('po'), array['director']);
select tests.login('buyer');
select lives_ok(format('select public.release_order(%L)', pg_temp.v('po')), 'version 2 is released');
select throws_like(pg_temp.receive(1), 'PO-006 (v2) is on hold until its new PO document%', 'still no goods');
select throws_ok(pg_temp.doc('acceptance', 'a2.pdf'), 'Generate the PO document first', 'the old letter does not carry over');
select lives_ok(pg_temp.doc('po', 'p2.pdf'), 'generating is open again for version 2');
select throws_like(pg_temp.doc('po', 'p3.pdf'), 'The PO document for PO-006 (v2) is already generated%', 'once');
select throws_like(pg_temp.receive(1), 'PO-006 (v2) is on hold until the vendor''s acceptance letter%', 'goods wait for the new letter');
select tests.login('accounts');
select throws_like(pg_temp.bill('B-3', 10), 'PO-006 (v2) is on hold until the vendor''s acceptance%', 'so do invoices');
select tests.login('buyer');
select lives_ok(pg_temp.doc('acceptance', 'a2.pdf'), 'the new letter goes on');
select is((select on_hold from public.list_po_tracker()), null, 'and the hold ends');
select lives_ok(pg_temp.receive(1), 'goods again');
select tests.login('accounts');
select lives_ok(pg_temp.bill('B-3', 10), 'invoices again');
select tests.logout();
select lives_ok(format('select tests.approve(''invoice'', %L, array[''director''])', pg_temp.v('i1')), 'the waiting invoice can be approved');
select lives_ok(format('select tests.approve(''advance'', %L, array[''director''])', pg_temp.v('po')), 'and the advance');
select is((select prev_po_file || ' ' || prev_acceptance_file from public.procurement_order_amendments where order_id = pg_temp.v('po') and cancelled_at is null), 'p1.pdf a1.pdf', 'version 1''s papers are kept');
select is(public.approval_title('order', pg_temp.v('po')) like '%PO-006 (v2)%', true, 'approval notices name the version');
select tests.person('stranger', tests.role('T Nobody', array['project:read']));
select tests.login('stranger');
select is((select count(*)::int from public.list_order_versions(pg_temp.v('po'))), 0, 'someone who cannot see POs sees no versions');
select tests.logout();
select is(has_function_privilege('authenticated', 'public.order_on_hold(uuid)', 'execute'), false, 'the hold is not a way to read other POs');
select is(public.po_label('PO-001', 1) || ',' || public.po_label('PO-001', 3), 'PO-001,PO-001 (v3)', 'the name itself');
select * from finish();
rollback;
