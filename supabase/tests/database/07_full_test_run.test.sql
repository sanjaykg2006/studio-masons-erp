-- Gaps closed by 0114: the budget gate on release, a waiting advance can't be
-- changed, a paid one can't be paid again, and approval states can't be written
-- by hand. (Two people at the same moment can't be shown in one connection; the
-- locks themselves are checked against the test ERP.)
begin;
\ir _helpers.psql
select plan(25);

select tests.person('buyer', tests.role('T Buyer', array[
  'project:read', 'procurement.order:read', 'procurement.order:issue', 'procurement.order:update',
  'procurement.vendor:read', 'procurement.vendor:create', 'procurement.vendor:update',
  'procurement.budget:read', 'procurement.budget:create', 'procurement.budget:update']));
select tests.person('senior', tests.role('T Senior', array['project:read', 'procurement.order:read', 'procurement.order:manage']));
select tests.person('pm', tests.role('T PM', array[
  'project:read', 'project:update', 'project:create', 'project.brief:read', 'project.brief:update',
  'project.change:read', 'project.change:create', 'finance.advance:read', 'finance.advance:update']));
select tests.person('approver', tests.role('T Approver'));
select tests.person('accounts', tests.role('T Accounts', array['project:read', 'finance.advance:read', 'finance.advance:issue']));
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
create function pg_temp.role_of(p_key text) returns uuid language sql stable as $$
  select role_id from public.profiles where id = tests.uid(p_key) $$;
select tests.stages('order', array[pg_temp.role_of('approver')]);
select tests.stages('advance', array[pg_temp.role_of('approver')]);

insert into t values ('project', tests.project('Tower A'));
insert into t values ('vendor', tests.vendor());
insert into t values ('line', tests.budget_line(pg_temp.v('project'), 10, 100));

-- ── Over budget ──────────────────────────────────────────────────────────────
insert into t values ('po', tests.draft_po('buyer', tests.intent_line(pg_temp.v('project'), pg_temp.v('line'), 12), pg_temp.v('vendor')));
select tests.approve('order', pg_temp.v('po'), array['approver']);
select tests.login('buyer');
select throws_like(format('select public.release_order(%L)', pg_temp.v('po')), '%over budget%',
                   'a PO over its budgeted quantity waits for the senior sign-off');
select tests.login('senior');
select lives_ok(format('select public.senior_bypass_order(%L)', pg_temp.v('po')), 'the senior clears it');
select tests.login('buyer');
select lives_ok(format('select public.release_order(%L)', pg_temp.v('po')), 'and then it can be released');

-- ── A dearer rate (0116) ─────────────────────────────────────────────────────
select tests.logout();
insert into t values ('line2', tests.budget_line(pg_temp.v('project'), 10, 100));
insert into t values ('dear', tests.draft_po('buyer', tests.intent_line(pg_temp.v('project'), pg_temp.v('line2'), 2), pg_temp.v('vendor'), 101));
insert into t values ('same', tests.draft_po('buyer', tests.intent_line(pg_temp.v('project'), pg_temp.v('line2'), 2), pg_temp.v('vendor'), 100));
select is(public.order_over_budget_by(pg_temp.v('dear')), 'rate', 'a rate above the budget counts as over budget');
select is(public.order_over_budget_by(pg_temp.v('same')), null, 'the budgeted rate does not');
select tests.approve('order', pg_temp.v('dear'), array['approver']);
select tests.login('buyer');
select throws_like(format('select public.release_order(%L)', pg_temp.v('dear')), '%over budget%', 'the dearer PO waits for the senior sign-off');
select tests.login('senior');
select lives_ok(format('select public.senior_bypass_order(%L)', pg_temp.v('dear')), 'the senior clears it');
select tests.login('buyer');
select lives_ok(format('select public.release_order(%L)', pg_temp.v('dear')), 'and then it is released');

-- ── Advances ─────────────────────────────────────────────────────────────────
select tests.login('pm');
select lives_ok(format('select public.request_po_advance(%L, 100, 0)', pg_temp.v('po')), 'an advance is requested');
select throws_like(format('select public.request_po_advance(%L, 900, 0)', pg_temp.v('po')), '%already waiting for approval%',
                   'its amount cannot change while the approver has it');
select tests.logout();
select tests.approve('advance', pg_temp.v('po'), array['approver']);
select is((select advance_payable from public.procurement_orders where id = pg_temp.v('po')), 100::numeric, 'the approved amount is the one requested');
select tests.login('accounts');
select lives_ok(format('select public.pay_po_advance(%L)', pg_temp.v('po')), 'Accounts pays it');
select throws_like(format('select public.pay_po_advance(%L)', pg_temp.v('po')), '%already paid%', 'but only once');

-- ── Approval states by hand ──────────────────────────────────────────────────
select tests.logout();
insert into public.procurement_vendors (name) values ('Waiting Co');
insert into t select 'waiting', id from public.procurement_vendors where name = 'Waiting Co';
select tests.login('buyer');
select throws_like(format('update public.procurement_vendors set status = ''approved'' where id = %L', pg_temp.v('waiting')),
                   '%through its approval%', 'a buyer cannot approve a vendor by hand');
select throws_like('insert into public.procurement_vendors (name, status) values (''Sneaky'', ''approved'')',
                   '%through its approval%', 'nor add one already approved');
select lives_ok(format('update public.procurement_vendors set trade = ''Steel'' where id = %L', pg_temp.v('waiting')), 'editing its details still works');
select lives_ok('insert into public.procurement_vendors (name) values (''Honest'')', 'and so does adding one');
select tests.logout();
insert into public.procurement_budgets (project_id, version_no, status) values (pg_temp.v('project'), 9, 'draft');
select tests.login('buyer');
select throws_like(format('update public.procurement_budgets set status = ''released'' where project_id = %L and version_no = 9', pg_temp.v('project')),
                   '%through its approval%', 'a budget cannot be released by hand');
select tests.login('pm');
select throws_like(format('insert into public.project_change_requests (project_id, title, status) values (%L, ''x'', ''approved'')', pg_temp.v('project')),
                   '%through its approval%', 'a change order cannot be raised already approved');
select lives_ok(format('insert into public.project_change_requests (project_id, title) values (%L, ''x'')', pg_temp.v('project')), 'an ordinary one can');
select throws_like(format('update public.projects set status = ''brief_approved'' where id = %L', pg_temp.v('project')),
                   '%through its approval%', 'a project cannot skip its brief approval');
select lives_ok(format('update public.projects set status = ''brief_in_progress'' where id = %L and status = ''draft''', pg_temp.v('project')), 'starting its brief still works');
select lives_ok(format('update public.projects set name = ''Tower B'' where id = %L', pg_temp.v('project')), 'and so does renaming it');
select tests.logout();

-- ── An administrator's late click (0115) ─────────────────────────────────────
select tests.person('second', tests.role('T Second'));
select tests.person('admin', tests.role('T Admin', array['*:read', '*:update']));
select tests.stages('vendor', array[pg_temp.role_of('approver'), pg_temp.role_of('second')]);
insert into public.procurement_vendors (name, created_by) values ('Two Step Co', tests.uid('buyer'));
insert into t select 'twostep', id from public.procurement_vendors where name = 'Two Step Co';
select tests.approve('vendor', pg_temp.v('twostep'), array['approver']);
select tests.login('admin');
select throws_like(format('select public.approval_decide(%L, true, null)', tests.request('vendor', pg_temp.v('twostep'))),
                   '%just moved on%', 'an administrator clicking right after the approver is asked to refresh');
select tests.login('second');
select lives_ok(format('select public.approval_decide(%L, true, null)', tests.request('vendor', pg_temp.v('twostep'))),
                'the next stage''s own approver is not held up');
select tests.logout();

select * from finish();
rollback;
