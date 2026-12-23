# Permissions / RBAC

Everything permission-related lives here. How a user *authenticates* is in
[`auth.md`](auth.md); permissions that depend on which project a user belongs to are
in [`project-access.md`](project-access.md).

## Access verbs

Eight verbs exist:

- The CRUD core — `create` / `read` / `update` / `delete` (shown in the UI as
  Create / View / Edit / Delete).
- The governance verbs — `review` / `approve` / `issue` / `manage`, used by approval
  workflows.

They're listed in `ACTIONS` (`core/rbac/types.ts`) and the DB `app_action` enum —
keep the two in sync.

## Resources

The `resource` is normally the module id. A module that gates several objects sets
`resources: [...]` on its `ModuleDefinition`, one matrix row each, with dotted names
(e.g. `design.project`). See [`modules.md`](modules.md).

## Role permissions

Roles and grants share one model: `roles` + `role_permissions`. A grant is a
`(resource, action)` pair recorded against a role. The grant alone does nothing —
enforcement happens in the DB and in the guards below.

## General modules

New non-general modules are department-scoped: an admin must add the module to a
department before that department's roles can be granted it. A module marked
**general** is available to every role without that step.

## Access matrix

Three screens hand out access. **Every resource has exactly one home at a time.**
Which one is a setting — `module_settings.home`, edited on Access Control → "Where
each module is set" (0086). The registry's `homes` lists the places a resource MAY
be set (only those its screens actually check; the first is the default), and
`effectiveHome()` resolves the stored choice. `is_general` is kept equal to
`home = 'company'` by a trigger; moving a module clears ticks in its old place.

| Screen | Who edits it | What it grants | `home` |
|---|---|---|---|
| Access Control `/access` (also Departments → IT) | Anyone holding Access Control — itself an IT People & Access tick that only a full-access Administrator can hand out (0085) | Job titles → company-wide screens (general modules, incl. Petty Cash). Also creates departments, allots their modules, appoints leads, invites people. | `company` |
| People & Access `/departments/<id>/people` | The lead, or anyone given People & Access | Per person, the department's own work: Tasks, Settings, People & Access (`everyDepartment`, built into every department) plus any tool set there (petty-cash pay and categories, Activity Log, Error Log). | `department` |
| Settings → Project roles `/departments/<id>/settings` (Design: `/design/settings`) | The lead, or anyone given Settings | Per project role, what it can do on a project. Two rows aren't tied to one project and apply wherever the role is held (any project, or every project): Projects · Create ("may start new projects") and Project · Templates (the shared library + default checklist). The app checks these with `canAnywhere` / `requireAnywhere` / `authorizeAnywhere`; the DB with `has_permission_anywhere()`. Four shared tools also live here and apply wherever the role is held: vendor list, company assets, design templates and billing branches. `has_permission()` reads their role ticks itself (`is_shared_tool()`, 0113), so screens check them with plain `can`. | `project` |

## Approval flows

Every approval chain is described on Access Control → **Approval flows**
(`/access/approvals`, `src/modules/access/approval-flows.ts`). Each flow has fixed
WORK steps (log, pay, raise, book…) and APPROVAL stages between them.

Flows on the approval engine (0089-0091) have editable stages
(`approval_stages`). Since `0092` a stage **names one role and only that role may
give it** (`approver = 'role'`, `role_id`):

- a **job title** (`roles.department_id is null`) — held on `profiles.role_id`;
- a department's **project role** — held on the item's OWN project, through
  `project_members` or a "sees all projects" team membership
  (`holds_role(role, project)`). A project role can only be named on a flow whose
  items sit on a project (`approval_flows.has_project`), and only from a
  department allotted that flow's module (`ApprovalFlow.module` →
  `department_modules`) — a department that doesn't run the module has no
  business approving it.

The only other kind is `dept_lead` (the requester's department lead), which
already named one position. A stage also carries the job titles that skip it, an
optional minimum amount, and whether the requester is blocked from their own item.

Three rules apply to every stage:

- **One role, nobody else.** Ticks no longer open a stage. The `approve` verbs
  that only ever fed a stage were retired with the grants people held
  (`0093`, `0094`): Purchase intents, Payment requests, Advances, Briefs and
  Change orders lost `approve`, Purchase orders lost `review`, Retention lost
  `manage`, and Petty Cash's "Billing check" and "Senior approval" rows folded
  into "See all claims" (their only remaining effect was widening who could see
  claims). The `approve` verbs that survive gate the work AROUND a stage, and
  each row says so in the matrix: Vendors re-status a decided vendor, Purchase
  orders approve a cancellation, Vendor invoices let Accounts reject one at
  booking.
- **A fresh pair of eyes.** Whoever decided an earlier stage of the same item
  cannot decide a later one — administrators included.
- **The administrator backup is recorded.** A full-access administrator can still
  act on any stage so nothing is ever stranded, but the decision is stamped
  `approval_decisions.is_override` and written to the Activity Log as
  `approval.override`.

Raising an item snapshots its applicable stages into an `approval_requests` row;
`approval_decide()` moves it on and `approval_finish()` applies the outcome to
the item.

## Department leads

"Lead-ness" is membership in `public.department_leads`, not a matrix grant (mirrors
project membership). A lead holds Tasks, Settings and People & Access automatically
and can tick them for others on People & Access; only the lead (or HR) can hand out
Settings or People & Access, so a delegate cannot pass on more than they were given.

The DB primitives (`0010_department_leads.sql`, widened in
`0078_one_home_per_permission.sql`):

- `is_department_lead(dept)` / `leads_any_department()` — lead-ness itself.
- `has_team_permission(dept, resource, action)` — one person's tick in ONE
  department. `has_permission()` unions team grants across every department, so
  department-scoped abilities must use this instead.
- `can_manage_team(dept)` (People & Access), `can_manage_department_roles(dept)`
  (Settings), `can_create_task(dept)` / `can_manage_department_tasks(dept)` (Tasks) —
  each is lead OR HR OR the matching tick.
- `manages_department(dept)` / `manages_any_department()` — who may READ a
  department's roles, modules, team and sub-teams; OR'd into those tables' RLS.
- `can_create_project()` — job title, or a project role with Projects · Create held
  on any project or on every project. Used by the `projects` insert policy.
- Writes go through SECURITY DEFINER RPCs that re-check the rule
  (`set_team_member_permission`, `set_department_role_permission`, …), so nobody
  gets a broad write policy.

## Enforcement helpers

- **`requirePermission('<id>','<action>')`** — page guard. Redirects to `/forbidden`
  with a clear message. Put it as the first line of the page.
- **`authorize('<id>','<action>')`** — server-action guard. Returns a readable
  "no permission" `ActionResult` the UI shows inline (never redirect mid-click):
  `const denied = await authorize('<id>','<action>'); if (denied) return denied;`
- **`<Can resource="<id>" action="...">`** / **`usePermissions()`** — UI gating so
  users don't see controls they can't use. Cosmetic only.

These are a convenience layer. **RLS in the database is the real boundary** — never
rely on app guards alone. See [`migrations.md`](migrations.md).
