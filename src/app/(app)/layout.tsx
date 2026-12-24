import type { ReactNode } from "react";

import { requireUser } from "@/core/auth/get-user";
import {
  getPermissions,
  hasAnyDepartment,
  hasDesignAccess,
  hasDesignTeamAccess,
  hasProjectAccess,
} from "@/core/rbac/permissions";
import { permissionKey } from "@/core/rbac/types";
import { AppShell } from "@/components/layout/app-shell";
import { getMyApprovalsNav } from "@/modules/approvals/data";
import { getMyNotifications } from "@/modules/notifications/data";

/**
 * Layout for every route in the (app) group. requireUser() guarantees an
 * authenticated user (redirecting to /login otherwise), so child pages can
 * assume a logged-in session. This is the server-side guard; middleware.ts is
 * the first line of defense.
 */
export default async function AppLayout({
  children,
}: {
  children: ReactNode;
}) {
  const user = await requireUser();
  const [perms, projectAccess, designAccess, designTeam, anyDept, approvals, notifications] = await Promise.all([
    getPermissions(),
    hasProjectAccess(),
    hasDesignAccess(),
    hasDesignTeamAccess(),
    hasAnyDepartment(),
    getMyApprovalsNav(),
    getMyNotifications(),
  ]);
  const permissions = [...perms];
  // Nav hints (cosmetic): some links aren't tied to a real permission grant.
  // RLS remains the real boundary in every case.
  //  - project-only members have no global grant but need the Projects link.
  if (projectAccess) {
    const key = permissionKey("project", "read");
    if (!permissions.includes(key)) permissions.push(key);
  }
  //  - design-team members reach the Design department (templates and/or the
  //    task board), even if they hold no template/folder grant of their own.
  if (designAccess || designTeam) {
    const key = permissionKey("design.template", "read");
    if (!permissions.includes(key)) permissions.push(key);
  }
  //  - anyone on a department's team gets the Departments hub link. Managing a
  //    department's people happens inside that hub (People & Access), so there's
  //    no separate Team Access link any more.
  if (anyDept) {
    const key = permissionKey("department.workspace", "read");
    if (!permissions.includes(key)) permissions.push(key);
  }
  //  - anyone who holds an approval stage gets the "Waiting for you" link.
  if (approvals.isApprover) permissions.push(permissionKey("approvals.mine", "read"));
  return (
    <AppShell
      user={user}
      permissions={permissions}
      navCounts={{ approvals: approvals.waiting }}
      notifications={notifications}
    >
      {children}
    </AppShell>
  );
}
