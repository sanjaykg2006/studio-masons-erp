import "server-only";

import { createClient } from "@/core/supabase/server";
import { waitingItemHref } from "@/modules/access/approval-data";
import { daysWaiting } from "@/modules/access/waiting";
import type { MyApproval, MyApprovalRow } from "@/modules/approvals/types";

/** Everything waiting on the signed-in person's approval, longest wait first. */
export async function listMyApprovals(): Promise<MyApprovalRow[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("my_waiting_approvals");
  // An empty list here would read as "nothing to approve", so don't hide a failure.
  if (error) throw new Error(`Could not load your approvals: ${error.message}`);
  const now = Date.now();
  return ((data ?? []) as MyApproval[]).map((a) => ({
    ...a,
    href: a.details.can_open ? waitingItemHref(a) : null,
    days_waiting: daysWaiting(a.waiting_since, now),
  }));
}

/** Whether to show the sidebar link, and its count. */
export async function getMyApprovalsNav(): Promise<{ isApprover: boolean; waiting: number }> {
  const supabase = await createClient();
  const { data } = await supabase.rpc("my_approvals_nav");
  const row = ((data ?? []) as { is_approver: boolean; waiting: number }[])[0];
  return { isApprover: row?.is_approver ?? false, waiting: row?.waiting ?? 0 };
}
