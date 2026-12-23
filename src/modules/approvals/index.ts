import { Stamp } from "lucide-react";

import type { ModuleDefinition } from "@/core/modules/registry";

/**
 * Waiting for you — everything the signed-in person is being asked to approve,
 * decided on one page. Holding an approval stage's role is what lets someone
 * see an item here (my_waiting_approvals, 0112), so there is no tick to give:
 * its link is gated by a synthetic "approvals.mine:read" hint injected in the
 * (app) layout for anyone who holds a stage.
 */
export const approvalsModule: ModuleDefinition = {
  id: "approvals",
  label: "Waiting for you",
  href: "/approvals",
  icon: Stamp,
  nav: true,
  requires: { resource: "approvals.mine", action: "read" },
};
