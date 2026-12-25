// Pure Procurement types — safe to import from client components.

import type { PaperKind, VendorOwnership } from "@/modules/procurement/vendor-papers";

export type VendorType = "supplier" | "subcontractor" | "service";
export type VendorStatus = "draft" | "approved" | "rejected";

export const VENDOR_TYPE_LABEL: Record<VendorType, string> = {
  supplier: "Supplier",
  subcontractor: "Subcontractor",
  service: "Service",
};

export const VENDOR_STATUS_LABEL: Record<VendorStatus, string> = {
  draft: "Pending",
  approved: "Approved",
  rejected: "Rejected",
};

/** A row from the vendor directory (as returned by list_vendors). */
export type Vendor = {
  id: string;
  name: string;
  type: VendorType;
  trade: string | null;
  contact_name: string | null;
  contact_phone: string | null;
  contact_email: string | null;
  address: string | null;
  gst: string | null;
  pan: string | null;
  status: VendorStatus;
  approved_by: string | null;
  approved_by_name: string | null;
  approved_at: string | null;
  created_at: string;
  /** Its approval request, the stage it waits on, and whether the viewer may
   * decide that stage (Access Control → Approval flows). */
  approval_id: string | null;
  stage_label: string | null;
  can_approve: boolean;
  /** Switched off: kept on record but not offered for new POs. */
  active: boolean;
  /** Projects where this vendor has a PO still open (that the viewer can see). */
  projects: string[];
  ownership: VendorOwnership | null;
  /** Which documents are on file. Opening them needs can_see_papers. */
  papers: PaperKind[];
  no_msme: boolean;
  /** Approves vendors, or makes payments. */
  can_see_papers: boolean;
};

/** The editable fields on a vendor (create + update share this shape). */
export type VendorInput = {
  name: string;
  type: VendorType;
  trade: string;
  contact_name: string;
  contact_phone: string;
  contact_email: string;
  address: string;
  gst: string;
  pan: string;
  ownership: VendorOwnership | "";
  /** On an edit, a blank Aadhaar, MSME or bank field keeps what is saved. */
  aadhaar_last4: string;
  no_msme: boolean;
  msme_number: string;
  bank_holder: string;
  bank_name: string;
  bank_account_no: string;
  bank_ifsc: string;
};

// ── Budget BOQ ───────────────────────────────────────────────────────────────

export type BudgetStatus = "draft" | "released";

export const BUDGET_STATUS_LABEL: Record<BudgetStatus, string> = {
  draft: "Draft",
  released: "Released",
};

export type BudgetLine = {
  id: string;
  ref: string | null;
  description: string;
  unit: string | null;
  qty: number;
  rate: number;
  amount: number;
  /** Supply / installation split, when the source BOQ priced them separately.
   * Null on a single-rate sheet — distinct from a genuine nil quote. Rates and
   * amounts both come straight from the sheet, so a package ties back to the
   * document even where the consultant's rate x qty doesn't equal their own
   * printed amount. `rate`/`amount` stay the combined figures used downstream. */
  supplyRate: number | null;
  installRate: number | null;
  supplyAmount: number | null;
  installAmount: number | null;
  sort: number;
};

export type BudgetPackage = {
  id: string;
  name: string;
  sort: number;
  lines: BudgetLine[];
};

/** A budget version in the version list (header only). */
export type BudgetVersion = {
  id: string;
  version_no: number;
  status: BudgetStatus;
  released_at: string | null;
  /** Set while a draft waits on its "Budget version" approval; locked meanwhile. */
  submitted_at: string | null;
  created_at: string;
};

/** The fully-loaded version currently on screen. */
export type BudgetDetail = BudgetVersion & {
  notes: string | null;
  packages: BudgetPackage[];
};

export type ProjectBudget = {
  versions: BudgetVersion[];
  current: BudgetDetail | null;
};

/** Project headline: released budget value vs value ordered on live POs. */
export type BudgetSpend = {
  budgetTotal: number;
  expenditureTotal: number;
};

/** Editable fields on a budget line. */
export type BudgetLineInput = {
  ref: string;
  description: string;
  unit: string;
  qty: number;
  rate: number;
};

// ── Purchase intents ─────────────────────────────────────────────────────────

export type IntentStatus = "pending" | "approved" | "rejected";

export const INTENT_STATUS_LABEL: Record<IntentStatus, string> = {
  pending: "Pending",
  approved: "Approved",
  rejected: "Rejected",
};

/** A row from list_project_intents. */
export type Intent = {
  id: string;
  status: IntentStatus;
  needed_by: string | null;
  notes: string | null;
  raised_by: string;
  raiser_name: string | null;
  created_at: string;
  approved_by: string | null;
  approver_name: string | null;
  approved_at: string | null;
  line_count: number;
  total_qty: number;
  over_budget_any: boolean;
  /** The viewer may decide the approval stage it is waiting on. */
  can_approve: boolean;
  can_withdraw: boolean;
  /** Its approval request, and the stage it waits on (Access Control → Approval flows). */
  approval_id: string | null;
  stage_label: string | null;
};

/** A line within an intent (from get_intent_lines). */
export type IntentLine = {
  id: string;
  budget_line_id: string;
  package_name: string;
  ref: string | null;
  description: string;
  unit: string | null;
  location: string | null;
  budgeted_qty: number;
  budget_rate: number;
  qty_requested: number;
  over_budget: boolean;
  bypass_approved_by: string | null;
  bypass_by_name: string | null;
};

/** A released budget line offered in the "raise intent" picker. */
export type ReleasedBudgetLine = {
  budget_line_id: string;
  package_name: string;
  ref: string | null;
  description: string;
  unit: string | null;
  budgeted_qty: number;
  committed_qty: number;
};

/** One line the user is adding to a new intent. */
export type IntentLineDraft = { budget_line_id: string; qty: number; location: string };

// ── Enter vendor rates (approved intent → draft POs) ─────────────────────────

/** An approved-intent line still awaiting a vendor (from list_intent_open_lines). */
export type OpenIntentLine = {
  intent_line_id: string;
  package_id: string;
  package_name: string;
  ref: string | null;
  description: string;
  unit: string | null;
  location: string | null;
  budget_rate: number;
  open_qty: number;
};

/** One open line assigned to a vendor with its rate, sent when generating POs. */
export type OrderLineAssignment = { intent_line_id: string; vendor_id: string; rate: number; gst_pct: number };

// ── Purchase orders + receipts ───────────────────────────────────────────────

export type OrderStatus = "draft" | "issued" | "closed" | "amending" | "cancelled";

export const ORDER_STATUS_LABEL: Record<OrderStatus, string> = {
  draft: "Draft",
  issued: "Issued",
  closed: "Closed",
  amending: "Amending",
  cancelled: "Cancelled",
};

/** A row from list_project_orders. */
export type OrderSummary = {
  id: string;
  po_number: string | null;
  vendor_id: string;
  vendor_name: string;
  status: OrderStatus;
  finance_reviewed_by: string | null;
  director_approved_by: string | null;
  issued_at: string | null;
  cancel_requested: boolean;
  line_count: number;
  total: number;
  budget_total: number;
  can_review: boolean;
  can_approve: boolean;
  can_issue: boolean;
  can_receive: boolean;
  can_cancel: boolean;
  can_approve_cancel: boolean;
  /** Its approval request: the stage it waits on and whether the viewer may
   * decide it (Access Control → Approval flows). */
  approval_id: string | null;
  approval_status: "pending" | "approved" | "rejected" | null;
  stage_label: string | null;
  can_decide: boolean;
};

/** A row from list_po_tracker: one PO in the company-wide number series. */
export type TrackedOrder = {
  id: string;
  po_number: string;
  version_no: number;
  status: OrderStatus;
  project_id: string;
  project_code: string | null;
  project_name: string;
  vendor_name: string;
  raised_at: string;
  raised_by: string | null;
  issued_at: string | null;
  /** Before GST, then the tax: see po-gst.ts for gst_kind. */
  base: number;
  cgst: number;
  sgst: number;
  igst: number;
  tax: number;
  gst_kind: "intra" | "inter" | null;
  received: number;
  /** Before GST, on invoices Accounts has approved. */
  invoiced: number;
  goods_done: boolean;
  invoice_done: boolean;
  approval_status: "pending" | "approved" | "rejected" | null;
  stage_label: string | null;
  last_remark: string | null;
  remark_count: number;
  /** Why nothing may be done on it just now (0126); null when it can be used. */
  on_hold: string | null;
};

/** A bill against a PO, before GST. Only an approved one counts as booked. */
export type OrderInvoice = {
  id: string;
  label: string;
  vendor_invoice_date: string;
  base: number;
  status: "pending_director" | "pending_accounts" | "approved" | "rejected";
};

/** What a released PO still needs before it closes: both halves done (0125). */
export function orderProgress(o: {
  received: number;
  invoiced: number;
  goods_done: boolean;
  invoice_done: boolean;
}): { goods: string; invoice: string } {
  return {
    goods: o.goods_done ? "All goods received" : o.received > 0 ? "Part received" : "No goods yet",
    invoice: o.invoice_done ? "Fully invoiced" : o.invoiced > 0 ? "Part invoiced" : "Not invoiced",
  };
}

/** A note Procurement left on a PO. */
export type OrderRemark = { id: string; body: string; created_at: string; created_name: string | null };

/** How a PO is named: "PO-006", and "PO-006 (v2)" once amended. Mirrors po_label() in the database. */
export const poLabel = (o: { po_number: string | null; version_no: number }) =>
  `${o.po_number ?? "PO"}${o.version_no > 1 ? ` (v${o.version_no})` : ""}`;

/** An earlier version of a PO, from list_order_versions. `id` is the amendment that replaced it. */
export type OrderVersion = {
  id: string;
  version_no: number;
  note: string | null;
  replaced_at: string;
  replaced_by: string | null;
  has_po: boolean;
  has_acceptance: boolean;
};

/** A PO header from get_order. */
export type OrderDetail = {
  id: string;
  po_number: string | null;
  intent_id: string | null;
  vendor_name: string;
  vendor_trade: string | null;
  vendor_type: VendorType;
  vendor_contact_name: string | null;
  vendor_contact_phone: string | null;
  vendor_contact_email: string | null;
  vendor_address: string | null;
  vendor_gstin: string | null;
  status: OrderStatus;
  notes: string | null;
  version_no: number;
  over_budget: boolean;
  po_file: string | null;
  acceptance_file: string | null;
  support_file: string | null;
  finance_reviewed_by: string | null;
  finance_reviewed_name: string | null;
  director_approved_by: string | null;
  director_approved_name: string | null;
  senior_bypass_by: string | null;
  senior_bypass_name: string | null;
  /** The GST branch Finance recorded on the PO; the PO document prints it. */
  billing_branch_id: string | null;
  issued_at: string | null;
  cancel_reason: string | null;
  cancel_requested_by: string | null;
  cancel_requested_name: string | null;
  cancelled_by: string | null;
  cancelled_name: string | null;
  can_review: boolean;
  can_approve: boolean;
  can_issue: boolean;
  can_receive: boolean;
  can_amend: boolean;
  can_cancel: boolean;
  can_approve_cancel: boolean;
  /** May clear an over-budget PO for release (the senior `manage` verb). */
  can_bypass: boolean;
  /** Its approval request: the stage it waits on and whether the viewer may
   * decide it (Access Control → Approval flows). */
  approval_id: string | null;
  approval_status: "pending" | "approved" | "rejected" | null;
  stage_label: string | null;
  can_decide: boolean;
  /** Why the viewer can't decide the waiting stage (set by getOrder). */
  wait_reason: string | null;
};

/** A PO line from get_order_lines, with the budgeted rate and received-so-far. */
export type OrderLine = {
  id: string;
  description: string;
  unit: string | null;
  location: string | null;
  qty_ordered: number;
  rate: number;
  amount: number;
  budget_rate: number | null;
  qty_received: number;
  gst_pct: number;
};

/** One line the user is receiving now. */
export type ReceiptLineDraft = { order_line_id: string; qty: number };

// ── Spreadsheet import ───────────────────────────────────────────────────────

export type BudgetImportLine = {
  ref: string | null;
  description: string;
  unit: string | null;
  qty: number;
  rate: number;
  /** Set only when the sheet split supply from installation. */
  supplyRate: number | null;
  installRate: number | null;
  supplyAmount: number | null;
  installAmount: number | null;
};
/** Self-check of a sheet: does the parsed line sum match the sheet's own stated
 * total? "ok" = matches (within 0.5%), "warn" = differs (sheetTotal shown so the
 * QS can eyeball it), "none" = the sheet has no usable total row to check against. */
export type BudgetImportReconcile =
  | { status: "ok"; sheetTotal: number }
  | { status: "warn"; sheetTotal: number }
  | { status: "none" };
export type BudgetImportPackage = {
  name: string;
  lines: BudgetImportLine[];
  total: number;
  reconcile: BudgetImportReconcile;
};
export type BudgetImportPreview = {
  packages: BudgetImportPackage[];
  warnings: string[];
};
