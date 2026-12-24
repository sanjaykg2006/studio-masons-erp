-- One PO number series across every project, and the tracker that lists it (0120).
begin;
\ir _helpers.psql
select plan(8);
select tests.person('buyer', tests.role('T Buyer', array['project:read', 'procurement.order:read', 'procurement.order:issue']));
select tests.person('viewer');
select tests.stages('order', array[tests.role('T Approver')]);
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
create function pg_temp.num(p text) returns text language sql stable as $$ select po_number from public.procurement_orders where id = pg_temp.v(p) $$;
delete from public.procurement_po_counter;
insert into t values ('a', tests.project('Tower A')), ('b', tests.project('Villa B')), ('vendor', tests.vendor());
insert into t values ('la', tests.budget_line(pg_temp.v('a'), 100)), ('lb', tests.budget_line(pg_temp.v('b'), 100));

insert into t values ('po1', tests.draft_po('buyer', tests.intent_line(pg_temp.v('a'), pg_temp.v('la'), 2), pg_temp.v('vendor')));
insert into t values ('po2', tests.draft_po('buyer', tests.intent_line(pg_temp.v('b'), pg_temp.v('lb'), 2), pg_temp.v('vendor')));
insert into t values ('po3', tests.draft_po('buyer', tests.intent_line(pg_temp.v('a'), pg_temp.v('la'), 2), pg_temp.v('vendor')));
select is(array[pg_temp.num('po1'), pg_temp.num('po2'), pg_temp.num('po3')], array['PO-001', 'PO-002', 'PO-003'],
          'numbers run on from one project to the next');

delete from public.projects where id = pg_temp.v('a');
insert into t values ('po4', tests.draft_po('buyer', tests.intent_line(pg_temp.v('b'), pg_temp.v('lb'), 2), pg_temp.v('vendor')));
select is(pg_temp.num('po4'), 'PO-004', 'a deleted PO''s number is not given again');
update public.procurement_po_counter set last_number = 999;
insert into t values ('po5', tests.draft_po('buyer', tests.intent_line(pg_temp.v('b'), pg_temp.v('lb'), 2), pg_temp.v('vendor')));
select is(pg_temp.num('po5'), 'PO-1000', 'and it carries on past 999');
select throws_ok(format('update public.procurement_orders set po_number = ''PO-002'' where id = %L', pg_temp.v('po4')), '23505', null,
                 'two POs can never share a number');

select tests.login('buyer');
select is((select array_agg(po_number) from public.list_po_tracker()), array['PO-1000', 'PO-004', 'PO-002'], 'the tracker lists them newest number first');
select is((select total from public.list_po_tracker() where po_number = 'PO-002'), 180::numeric, 'with their value');
select throws_ok('update public.procurement_po_counter set last_number = 1', '42501', null, 'nobody can move the counter by hand');
select tests.login('viewer');
select is((select count(*)::int from public.list_po_tracker()), 0, 'someone with no access to POs sees none');
select tests.logout();
select * from finish();
rollback;
