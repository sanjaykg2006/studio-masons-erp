import { listMyApprovals } from "@/modules/approvals/data";
import { MyApprovalsView } from "@/modules/approvals/components/my-approvals-view";

/**
 * Waiting for you. Open to anyone signed in: the database returns only items
 * whose current approval stage this person holds.
 */
export default async function MyApprovalsPage() {
  return <MyApprovalsView items={await listMyApprovals()} />;
}
