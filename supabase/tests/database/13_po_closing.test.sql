-- A PO closes when its goods are in and it is fully invoiced (0125).
begin;
\ir _helpers.psql
select plan(18);
select tests.person('buyer', tests.role('T Buyer', array['project:read', 'procurement.order:read', 'procurement.order:issue', 'procurement.order:update', 'procurement.receipt:create']));
select tests.person('director', tests.role('T Director', array['procurement.order:approve']));
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
create function pg_temp.st(p text) returns text language sql stable as $$ select status::text from public.procurement_orders where id = pg_temp.v(p) $$;
create function pg_temp.receive(p text, n numeric) returns void language sql as $$
  select public.record_receipt(pg_temp.v(p), null, '', tests.receive(tests.order_line(pg_temp.v(p)), n), null, null, tests.grn(pg_temp.v(p))) $$;
create function pg_temp.bill(p text, p_no text, p_base numeric, p_status text) returns void language sql security definer as $$
  insert into public.finance_invoices (project_id, order_id, vendor_id, invoice_no, vendor_invoice_no, vendor_invoice_date, status, base_value)
  select o.project_id, o.id, o.vendor_id, p_no, p_no, current_date, p_status::public.finance_invoice_status, p_base from public.procurement_orders o where o.id = pg_temp.v(p) $$;
insert into t values ('project', tests.project('Tower A')), ('vendor', tests.vendor());
insert into t values ('a', tests.issued_po(pg_temp.v('project'), pg_temp.v('vendor'), 10, 100)), ('b', tests.issued_po(pg_temp.v('project'), pg_temp.v('vendor'), 10, 100));

-- ── Goods first, invoices after ──────────────────────────────────────────────
select tests.login('buyer');
select pg_temp.receive('a', 10);
select is(pg_temp.st('a'), 'issued', 'all goods in, nothing invoiced: still Issued');
select is((select goods_done and not invoice_done from public.list_po_tracker() where id = pg_temp.v('a')), true, 'and the tracker says which half is missing');
select throws_like(format('select public.request_order_cancel(%L, ''x'')', pg_temp.v('a')), 'All its goods are received%', 'it can no longer be cancelled');
select pg_temp.bill('a', 'I-1', 600, 'approved');
select is(pg_temp.st('a'), 'issued', 'part invoiced: still Issued');
select is((select invoiced from public.list_po_tracker() where id = pg_temp.v('a')), 600::numeric, 'with the booked value so far');
select pg_temp.bill('a', 'I-2', 400, 'pending_accounts');
select is(pg_temp.st('a'), 'issued', 'an invoice still with Accounts does not count');
select tests.logout();
update public.finance_invoices set status = 'approved' where invoice_no = 'I-2';
select is(pg_temp.st('a'), 'closed', 'once Accounts approves it, the PO closes');

-- ── Invoices first, goods after ──────────────────────────────────────────────
select tests.login('buyer');
select pg_temp.bill('b', 'I-3', 999.5, 'approved');
select is(pg_temp.st('b'), 'issued', 'fully invoiced with no goods: still Issued');
select pg_temp.receive('b', 4);
select is(pg_temp.st('b'), 'issued', 'and with part of them');
select public.request_order_cancel(pg_temp.v('b'), 'Vendor is late');
select pg_temp.receive('b', 6);
select is(pg_temp.st('b'), 'closed', 'the last delivery closes it, a rupee of rounding aside');
select is((select cancel_requested_at is null from public.procurement_orders where id = pg_temp.v('b')), true, 'and settles the open cancellation request');
select is((select string_agg(base || ' ' || status, ',') from public.list_order_invoices(pg_temp.v('b'))), '999.5 approved', 'the PO lists its invoices');
select tests.logout();

-- ── It opens again if that stops being true ──────────────────────────────────
update public.finance_invoices set base_value = 300 where invoice_no = 'I-2';
select is(pg_temp.st('a'), 'issued', 'less invoiced than the PO: Issued again');
select tests.login('buyer');
select public.start_amendment(pg_temp.v('a'), 'final rate');
select tests.logout();
select is(pg_temp.st('a'), 'amending', 'a received PO can still be corrected');
update public.procurement_order_lines set rate = 90 where order_id = pg_temp.v('a');
update public.procurement_orders set status = 'issued', issued_at = now() where id = pg_temp.v('a');
select is(pg_temp.st('a'), 'issued', 'released again, it waits for the new version''s papers (0126)');
update public.procurement_orders set po_file = 'v2.pdf', acceptance_file = 'a2.pdf' where id = pg_temp.v('a');
select is(pg_temp.st('a'), 'closed', 'and closes with them when the value now matches the invoices');
select is((select count(*)::int from public.notifications where title like '%released' or title like '%changed and released'), 0, 'closing and opening tell nobody a PO was released');
update public.procurement_orders set status = 'cancelled' where id = pg_temp.v('a');
update public.finance_invoices set base_value = 1 where invoice_no = 'I-2';
select is(pg_temp.st('a'), 'cancelled', 'a cancelled PO stays cancelled');
select * from finish();
rollback;
