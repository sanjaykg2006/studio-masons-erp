// Pure Finance types + the shared money-math — safe to import from client components.

export type InvoiceStatus = "pending_director" | "pending_accounts" | "approved" | "rejected";
export type PaymentStatus = "pending_director" | "approved" | "paid" | "rejected";
export type RetentionStatus = "held" | "paid";

export const INVOICE_STATUS_LABEL: Record<InvoiceStatus, string> = {
  pending_director: "Awaiting Director",
  pending_accounts: "Awaiting Accounts",
  approved: "Approved",
  rejected: "Rejected",
};

export const PAYMENT_STATUS_LABEL: Record<PaymentStatus, string> = {
  pending_director: "Awaiting Director",
  approved: "Approved — to pay",
  paid: "Paid",
  rejected: "Rejected",
};

export const PRIORITY_LABEL: Record<string, string> = {
  low: "Low",
  medium: "Medium",
  high: "High",
};

// ── Invoices ─────────────────────────────────────────────────────────────────

/** A single GST base line on an invoice. */
export type TaxLine = { base: number; sgst: number; cgst: number; igst: number };
/** Form shape for a tax line (string-backed inputs). */
export type TaxLineForm = { base: string; sgst: string; cgst: string; igst: string };
export const emptyTaxLine = (): TaxLineForm => ({ base: "", sgst: "9", cgst: "9", igst: "0" });
export const MAX_TAX_LINES = 4;

/** A row from list_project_invoices. */
export type InvoiceSummary = {
  id: string;
  invoice_no: string;
  vendor_invoice_no: string;
  vendor_name: string;
  po_number: string | null;
  vendor_invoice_date: string;
  due_date: string | null;
  status: InvoiceStatus;
  base_value: number;
  amount_total: number;
  amount_payable: number;
  requested_amount: number;
  remaining: number;
  days_due: number | null;
  /** Why its PO is on hold, while it still needs approving or booking. */
  on_hold: string | null;
  cap_bypassed: boolean;
  over_cap: boolean;
  /** May decide the approval stage it is waiting on. */
  can_approve: boolean;
  can_book: boolean;
  can_manage: boolean;
  can_raise_payment: boolean;
  can_delete: boolean;
  /** Its approval request and the stage it waits on (Access Control → Approval flows). */
  approval_id: string | null;
  stage_label: string | null;
};

/** The full invoice header from get_invoice. */
export type InvoiceDetail = {
  id: string;
  invoice_no: string;
  vendor_invoice_no: string;
  vendor_invoice_date: string;
  due_date: string | null;
  vendor_name: string;
  po_number: string | null;
  order_id: string;
  status: InvoiceStatus;
  base_value: number;
  gst_amount: number;
  other_charges: number;
  amount_total: number;
  tds_pct: number | null;
  tds_amount: number;
  advance_deducted: number;
  retention_held: boolean;
  retention_amount: number;
  amount_payable: number;
  requested_amount: number;
  remaining: number;
  file_path: string | null;
  remarks: string | null;
  advance_remaining: number;
  cap_bypassed: boolean;
  over_cap: boolean;
  director_approved_name: string | null;
  accounts_approved_name: string | null;
  can_approve: boolean;
  can_book: boolean;
  can_manage: boolean;
};

export type InvoiceLine = { id: string; base: number; sgst: number; cgst: number; igst: number };

// ── Payment requests ─────────────────────────────────────────────────────────

export type PaymentSummary = {
  id: string;
  invoice_no: string;
  vendor_name: string;
  amount: number;
  priority: string;
  status: PaymentStatus;
  notes: string | null;
  created_at: string;
  /** May decide the approval stage it is waiting on. */
  can_approve: boolean;
  can_pay: boolean;
  approval_id: string | null;
  stage_label: string | null;
};

// ── Retention ────────────────────────────────────────────────────────────────

export type RetentionRow = {
  id: string;
  invoice_no: string;
  vendor_name: string;
  amount: number;
  due_date: string;
  status: RetentionStatus;
  is_due: boolean;
  early_requested: boolean;
  early_approved: boolean;
  can_pay: boolean;
  can_request_early: boolean;
  /** May decide the early-release stage it is waiting on. */
  can_approve_early: boolean;
  approval_id: string | null;
  stage_label: string | null;
};

// ── POs & advances ───────────────────────────────────────────────────────────

export type FinanceOrder = {
  id: string;
  po_number: string | null;
  vendor_id: string;
  vendor_name: string;
  /** The vendor's GSTIN, to check a bill's GST type. */
  vendor_gstin: string | null;
  status: string;
  po_total: number;
  /** Why nothing may be done on the PO just now; null when it can be used. */
  on_hold: string | null;
  acceptance_on_file: boolean;
  fixed_contract: boolean;
  contract_start: string | null;
  contract_end: string | null;
  billing_branch_id: string | null;
  billing_branch_name: string | null;
  billing_branch_gstin: string | null;
  advance_requested: number | null;
  advance_tds_pct: number | null;
  advance_payable: number | null;
  advance_consumed: number | null;
  advance_remaining: number;
  advance_approved_at: string | null;
  advance_paid_at: string | null;
  can_set_terms: boolean;
  /** May decide the advance's approval stage. */
  can_approve_advance: boolean;
  can_pay_advance: boolean;
  advance_approval_id: string | null;
  advance_stage_label: string | null;
};

export type BillingBranch = {
  id: string;
  name: string;
  gstin: string | null;
  address: string | null;
  /** State printed as "Place of Supply" on the PO billing block. */
  place_of_supply: string | null;
  active: boolean;
};

// ── Reports ──────────────────────────────────────────────────────────────────

export type FinanceSummary = {
  total_owed: number;
  paid_this_month: number;
  advances_unpaid: number;
  retention_held: number;
};

export type VendorOutstanding = {
  vendor_id: string;
  vendor_name: string;
  invoiced: number;
  paid: number;
  retention_held: number;
  outstanding: number;
};

export type InvoiceAgeing = {
  invoice_no: string;
  vendor_name: string;
  project_name: string;
  base_value: number;
  gst_amount: number;
  tds_amount: number;
  amount_payable: number;
  paid: number;
  outstanding: number;
  approved_on: string;
  due_date: string | null;
  days_due: number;
};

// ── The money math (shared by the approve modal preview + display) ───────────

/** Round to 2 decimals (paise), matching the DB's round(x, 2). */
const round2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;

/**
 * Single source of truth for the accounts-approval maths. Mirrors the DB's
 * accounts_approve_invoice so the modal preview matches what the server stores.
 * TDS is charged on the work value (base + other charges), GST excluded;
 * retention is 5% of the base (work) value. All amounts rounded to paise.
 */
/**
 * The invoice money math, for the live preview shown before approval.
 *
 * MIRRORED BY the database function accounts_approve_invoice (migration 0063),
 * which is what actually gets saved. Neither can call the other: the preview
 * must run in the browser with no round trip, and the database must not trust a
 * figure the browser sent it. So the two are kept in step BY HAND -- change one
 * and you must change the other, then check money.test.ts still passes.
 *
 * One difference exists today and is harmless: this rounds the base+GST
 * subtotal before adding other charges, where SQL rounds the whole sum once.
 */
export function computeApproval(opts: {
  lines: TaxLine[];
  otherCharges: number;
  tdsPct: number;
  deductAdvance: boolean;
  advanceAmount: number;
  holdRetention: boolean;
  advanceRemaining: number;
}) {
  const baseSum = opts.lines.reduce((s, l) => s + l.base, 0);
  const gstSum = round2(opts.lines.reduce((s, l) => s + (l.base * (l.sgst + l.cgst + l.igst)) / 100, 0));
  const other = round2(opts.otherCharges);
  const total = round2(baseSum + gstSum);
  const subtotal = round2(total + other); // the full bill: base + GST + other
  const deduct = opts.deductAdvance
    ? Math.min(opts.advanceAmount, subtotal, opts.advanceRemaining)
    : 0;
  const afterAdvance = Math.max(0, subtotal - deduct);
  // TDS on the work value (base + other), GST excluded.
  const tdsAmount = round2(((baseSum + other) * opts.tdsPct) / 100);
  // Retention is 5% of the base (work) value.
  const retentionAmount = opts.holdRetention ? round2(baseSum * 0.05) : 0;
  const payable = Math.max(0, round2(subtotal - deduct - tdsAmount - retentionAmount));
  return { baseSum, gstSum, total, subtotal, deduct, afterAdvance, tdsAmount, retentionAmount, payable };
}

/** Rupee formatter used across the module. */
export function inr(n: number): string {
  // Whole rupees stay short (₹500); anything with paise shows both digits (₹500.50).
  const v = Math.round((n ?? 0) * 100) / 100;
  return `₹${v.toLocaleString("en-IN", {
    minimumFractionDigits: Number.isInteger(v) ? 0 : 2,
    maximumFractionDigits: 2,
  })}`;
}
