import { Wallet } from "lucide-react";

import type { ModuleDefinition } from "@/core/modules/registry";

/**
 * Expenses & Petty Cash — one page, two tabs. ANY employee files a personal
 * expense, with its bill; only Directors file petty cash (0118). It is not
 * project-gated, so the sidebar shows it to everyone (the module declares
 * `resources`, not a top-level `read` action). Both run the same chain — Billing
 * check → senior approval → Accounts pays.
 *
 * Who approves the Billing check and Senior approval is no longer a tick: since
 * 0092 each approval stage names one role, set on Access Control → Approval
 * flows. What is left here is the work either side of those stages:
 *   pettycash.file     Access Control job titles — file petty cash
 *   pettycash.pay      Finance department's People & Access — pay a claim
 *   pettycash.entry    see everyone's claims (whoever a stage is waiting on can
 *                      already see that claim without this)
 *   pettycash.category Billing department's People & Access — the category list
 * Both are checked with has_permission, which reads job titles and People &
 * Access but never project roles.
 */
export const pettyCashModule: ModuleDefinition = {
  id: "pettycash",
  label: "Expenses & Petty Cash",
  href: "/pettycash",
  icon: Wallet,
  resources: [
    {
      id: "pettycash.file",
      label: "Petty Cash · File",
      actions: ["create"],
      note: "Everyone can file personal expenses. Full access doesn't include this: an administrator needs the tick too",
      homes: ["company"],
    },
    {
      id: "pettycash.pay",
      label: "Petty Cash · Pay",
      actions: ["issue"],
      homes: ["department", "company"],
    },
    {
      id: "pettycash.entry",
      label: "Petty Cash · See all claims",
      actions: ["read"],
      note: "Everyone sees their own; whoever a stage is waiting on sees that claim too",
      homes: ["company", "department"],
    },
    {
      id: "pettycash.category",
      label: "Petty Cash · Categories",
      actions: ["manage"],
      homes: ["department", "company"],
    },
  ],
};
