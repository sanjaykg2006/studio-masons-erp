-- Role ticks on the shared tools (0113): a project role's tick on the vendor
-- list counts for whoever holds the role, and only there.
begin;
\ir _helpers.psql
select plan(9);

select tests.person('member');       -- holds the role on one project
select tests.person('everywhere');   -- holds it on every project
select tests.person('other');        -- a colleague with no role
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
insert into t values ('project', tests.project('Tower A'));
insert into t select 'dept', id from public.departments where key = 'procurement';
insert into t values ('role', tests.role('T Buyer', array['procurement.vendor:read', 'procurement.order:read', 'audit:read']));
update public.roles set department_id = pg_temp.v('dept') where id = pg_temp.v('role');
insert into public.project_members (project_id, user_id, role_id) values (pg_temp.v('project'), tests.uid('member'), pg_temp.v('role'));
insert into public.team_members (department_id, user_id, all_projects, all_projects_role_id)
values (pg_temp.v('dept'), tests.uid('everywhere'), true, pg_temp.v('role'));
select tests.vendor('Seen Supplies');

select tests.login('member');
select ok(public.has_permission('procurement.vendor', 'read'), 'a role held on one project opens the vendor list');
select ok(exists (select 1 from public.list_vendors() where name = 'Seen Supplies'), 'and the list loads');
select ok(not public.has_permission('procurement.vendor', 'create'), 'but only for what the role ticks');
select ok(not public.has_permission('procurement.order', 'read'), 'project work still counts only on its project');
select ok(not public.has_permission('audit', 'read'), 'and back-office screens never read project roles');
select ok(exists (select 1 from public.my_permissions() where resource = 'procurement.vendor' and action = 'read'),
          'the app is told about it, so the screens show');

select tests.login('everywhere');
select ok(public.has_permission('procurement.vendor', 'read'), 'a role held on every project opens it too');

select tests.login('other');
select ok(not public.has_permission('procurement.vendor', 'read'), 'someone without the role sees nothing');
select throws_ok('select * from public.my_shared_tool_ticks()', '42501', null, 'the helper cannot be called directly');
select tests.logout();

select * from finish();
rollback;
