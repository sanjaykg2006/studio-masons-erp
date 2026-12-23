-- Studio-Masons ERP — role ticks work for the four shared tools too.
-- Run AFTER 0112_my_waiting_approvals.sql.
--
-- WHY
--   The vendor list, company assets, design templates and billing branches were
--   ticked per person on People & Access and never looked at project roles. The
--   role ticks set up before that rule (0086) stayed behind, unseen and doing
--   nothing: a Procurement Manager could not open the vendor list until someone
--   ticked them by name.
--
-- WHAT THIS CHANGES
--   1. For these four, a tick on a project role counts for anyone who holds that
--      role, on one project or on every project. The tools aren't tied to a
--      project, so it applies to the whole list. (Project templates already work
--      this way.) Nothing else about has_permission changes.
--   2. They are now set on Settings → Project roles, where the old ticks show.
--      Access Control → "Where each module is set" can still move them.
--   3. A person ticked by name keeps what they had: the tick moves to the role
--      they hold on every project. Someone with no such role keeps their own tick.
--   4. Removes the one role tick nothing reads (Projects → Review).

create or replace function public.is_shared_tool(p_resource text)
returns boolean
language sql immutable set search_path = public
as $$
  select p_resource in ('procurement.vendor', 'inventory.asset', 'design.template', 'finance.settings');
$$;

-- The shared-tool ticks the caller has through a project role.
create or replace function public.my_shared_tool_ticks()
returns table (resource text, action public.app_action)
language sql stable security definer set search_path = public
as $$
  select distinct rp.resource, rp.action
  from public.role_permissions rp
  where public.is_shared_tool(rp.resource)
    and rp.role_id in (
      select m.role_id from public.project_members m where m.user_id = auth.uid()
      union
      select tm.all_projects_role_id from public.team_members tm
      where tm.user_id = auth.uid() and tm.all_projects
    );
$$;
revoke execute on function public.my_shared_tool_ticks() from public, anon, authenticated;

create or replace function public.has_permission(
  p_resource text,
  p_action   public.app_action
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.profiles p
      join public.role_permissions rp on rp.role_id = p.role_id
      where p.id = auth.uid()
        and rp.action = p_action
        and rp.resource in (p_resource, '*')
    )
    or exists (
      select 1
      from public.team_member_permissions tmp
      where tmp.user_id = auth.uid()
        and tmp.action = p_action
        and tmp.resource in (p_resource, '*')
    )
    or (public.is_shared_tool(p_resource) and exists (
      select 1 from public.my_shared_tool_ticks() t
      where t.resource = p_resource and t.action = p_action
    ));
$$;

create or replace function public.my_permissions()
returns table (resource text, action public.app_action)
language sql
stable
security definer
set search_path = public
as $$
  select rp.resource, rp.action
  from public.profiles p
  join public.role_permissions rp on rp.role_id = p.role_id
  where p.id = auth.uid()
  union
  select tmp.resource, tmp.action
  from public.team_member_permissions tmp
  where tmp.user_id = auth.uid()
  union
  select t.resource, t.action from public.my_shared_tool_ticks() t;
$$;

-- ── Move the four, keeping everyone's access ─────────────────────────────────
insert into public.role_permissions (role_id, resource, action)
select distinct tm.all_projects_role_id, tp.resource, tp.action
from public.team_member_permissions tp
join public.team_members tm
  on tm.user_id = tp.user_id and tm.department_id = tp.department_id
 and tm.all_projects and tm.all_projects_role_id is not null
join public.module_settings ms on ms.module_id = tp.resource and ms.home = 'department'
where public.is_shared_tool(tp.resource)
  -- Full-access administrators already have everything; don't widen a role for them.
  and not exists (
    select 1 from public.profiles p
    join public.role_permissions rp on rp.role_id = p.role_id
    where p.id = tp.user_id and rp.resource = '*'
  )
on conflict do nothing;

delete from public.team_member_permissions tp
using public.module_settings ms
where ms.module_id = tp.resource and ms.home = 'department'
  and public.is_shared_tool(tp.resource)
  and (
    exists (
      select 1 from public.team_members tm
      join public.role_permissions rp
        on rp.role_id = tm.all_projects_role_id and rp.resource = tp.resource and rp.action = tp.action
      where tm.user_id = tp.user_id and tm.all_projects
    )
    or exists (
      select 1 from public.profiles p
      join public.role_permissions rp on rp.role_id = p.role_id
      where p.id = tp.user_id and rp.resource = '*'
    )
  );

update public.module_settings set home = 'project'
where home = 'department' and public.is_shared_tool(module_id);

delete from public.role_permissions rp
using public.roles r
where r.id = rp.role_id and r.department_id is not null
  and rp.resource = 'project' and rp.action = 'review';
