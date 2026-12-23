/** One fact about an item waiting for approval. Built in approval_item_details (0112). */
export type ApprovalField = {
  label: string;
  value: string | number;
  kind?: "text" | "money" | "date" | "warning";
};

export type ApprovalLine = {
  description: string;
  unit?: string | null;
  qty?: number;
  rate?: number;
  amount?: number;
};

export type MyApproval = {
  /** The approval request, which is what gets decided. */
  id: string;
  flow_id: string;
  flow_label: string;
  item_id: string;
  project_id: string | null;
  project_label: string | null;
  requester_name: string | null;
  waiting_since: string;
  stage_label: string;
  stage_no: number;
  stage_count: number;
  details: { fields: ApprovalField[]; lines: ApprovalLine[]; can_open: boolean };
};

/** A row for the page: the item plus where it lives and how long it has waited. */
export type MyApprovalRow = MyApproval & {
  /** Its own page, when this person may open it. */
  href: string | null;
  days_waiting: number;
};

/**
 * Briefs are decided on their own page: the answers have to be read there, and
 * approving one also files its PDF.
 */
export function decidedOnOwnPage(flowId: string): boolean {
  return flowId === "brief" || flowId === "brief_revision";
}
