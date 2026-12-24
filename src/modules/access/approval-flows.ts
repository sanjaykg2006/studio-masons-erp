/**
 * Every approval flow in the ERP, step by step, with the tick each step needs.
 *
 * Approval STAGES no longer work off ticks: each names one role and only that
 * role may give it (0092). This file describes the fixed WORK steps around
 * them, which are still tick-gated.
 *
 * The flows themselves are fixed in the database (each step is its own RPC
 * with its own status), so this is a DESCRIPTION of them, not a switch: the
 * "Approval flows" page reads it, then fills in from live data who can do each
 * step today. Each step's resource/action is the exact check the step's RPC
 * makes (verified against the migrations); approval-flows.test.ts keeps every
 * one pointing at a real registry resource and verb.
 */
import type { Action } from "@/core/rbac/types";

export type FlowStep = {
  /** What happens at this step, in plain words. */
  label: string;
  /** The tick that allows it; omitted when anyone may do it. */
  resource?: string;
  action?: Action;
  /** Anything that applies on top of holding the tick. */
  rule?: string;
  /** Only happens in some cases (e.g. an over-budget PO). */
  optional?: boolean;
  /** Placeholder: the flow's editable approval stages (from the database) go
   * here — each names the one role that may give it. Only in flows with an
   * `engineId`. */
  stages?: boolean;
};

export type ApprovalFlow = {
  id: string;
  /** The approval_flows id when its approval stages are editable (0089). */
  engineId?: string;
  /**
   * The module its items belong to, for a flow whose items sit on a project.
   * Only departments allotted this module may have one of their project roles
   * named on a stage — a department that doesn't run the module has no business
   * approving it. Checked against the registry by approval-flows.test.ts.
   */
  module?: string;
  label: string;
  /** Where in the ERP it happens. */
  where: string;
  steps: FlowStep[];
  /** Rules for the whole flow. */
  rules?: string[];
};

export const APPROVAL_FLOWS: ApprovalFlow[] = [
  {
    id: "pettycash",
    engineId: "pettycash",
    label: "Petty cash or personal expense",
    where: "Expenses & Petty Cash",
    steps: [
      {
        label: "File a claim",
        rule: "Anyone files a personal expense, with its bill. Petty cash needs the Petty Cash · File tick on the job title (Directors).",
      },
      { label: "Approval stages", stages: true },
      {
        label: "Pay",
        resource: "pettycash.pay",
        action: "issue",
        rule: "Nobody pays or rejects their own claim.",
      },
    ],
    rules: [
      "A claim is approved or rejected by the one role the stage it is waiting on names.",
      "Full-access administrators are the backup on any stage — never on their own claim, and every such decision is recorded as an override.",
      "Changing who gives a stage also moves claims already waiting at it; adding, removing or reordering stages affects new claims only.",
    ],
  },
  {
    id: "invoice",
    engineId: "invoice",
    module: "finance.invoice",
    label: "Vendor invoice",
    where: "Project → Finance",
    steps: [
      { label: "Enter the invoice", resource: "finance.invoice", action: "create" },
      { label: "Approval stages", stages: true },
      { label: "Accounts books it", resource: "finance.invoice", action: "review" },
      {
        label: "Override the PO amount cap",
        resource: "finance.invoice",
        action: "manage",
        optional: true,
        rule: "Only when the invoice is more than what is left on the PO; without it the last stage refuses to approve.",
      },
    ],
    rules: ["Accounts can also reject an invoice at the booking step."],
  },
  {
    id: "payment",
    engineId: "payment",
    module: "finance.payment",
    label: "Payment request",
    where: "Project → Finance",
    steps: [
      { label: "Raise the request", resource: "finance.payment", action: "create" },
      { label: "Approval stages", stages: true },
      { label: "Pay", resource: "finance.payment", action: "issue" },
    ],
    rules: ["Rejecting frees the amount back on the invoice."],
  },
  {
    id: "advance",
    engineId: "advance",
    module: "finance.advance",
    label: "PO advance",
    where: "Project → Finance",
    steps: [
      { label: "Request the advance / set the PO terms", resource: "finance.advance", action: "update" },
      { label: "Approval stages", stages: true },
      { label: "Pay", resource: "finance.advance", action: "issue" },
    ],
    rules: ["Turning an advance down clears the request, so a fresh one can be made."],
  },
  {
    id: "retention",
    engineId: "retention_early",
    module: "finance.retention",
    label: "Early release of retention",
    where: "Project → Finance",
    steps: [
      { label: "Request early release", resource: "finance.retention", action: "update" },
      { label: "Approval stages", stages: true },
      { label: "Pay", resource: "finance.retention", action: "issue" },
    ],
    rules: [
      "Retention that reaches its 12-month date goes straight to Pay.",
      "Turning a request down clears it, so it can be asked for again.",
    ],
  },
  {
    id: "intent",
    engineId: "intent",
    module: "procurement.intent",
    label: "Purchase intent",
    where: "Project → Purchase intents",
    steps: [
      { label: "Raise the intent", resource: "procurement.intent", action: "create" },
      { label: "Approval stages", stages: true },
    ],
    rules: [
      "Approving the last stage also folds any line that already has a live PO into that PO's amendment.",
      "The person who raised an intent can still withdraw it while it is pending.",
    ],
  },
  {
    id: "order",
    engineId: "order",
    module: "procurement.order",
    label: "Purchase order",
    where: "Project → Purchase orders",
    steps: [
      {
        label: "Generate POs from an approved intent",
        resource: "procurement.order",
        action: "issue",
      },
      { label: "Approval stages", stages: true },
      {
        label: "Senior sign-off",
        resource: "procurement.order",
        action: "manage",
        optional: true,
        rule: "Only when the PO goes over a budgeted quantity or rate.",
      },
      { label: "Release the PO", resource: "procurement.order", action: "issue" },
    ],
    rules: [
      "A PO can only be released once its approval is complete; the stages decide how many sign-offs that takes.",
      "Refusing a stage leaves the PO a draft — it can be sent for approval again.",
      "Amending an issued PO sends it through its stages afresh.",
      "Cancelling an issued PO is requested with Purchase orders → Edit and approved with Purchase orders → Approve.",
    ],
  },
  {
    id: "budget",
    engineId: "budget",
    module: "procurement.budget",
    label: "Budget version",
    where: "Project → Budget BOQ",
    steps: [
      { label: "Send a version for approval", resource: "procurement.budget", action: "update" },
      { label: "Approval stages", stages: true },
    ],
    rules: [
      "Every version, v1 included, becomes the project's budget only when the last stage approves it; it is locked while it waits.",
      "Sending it back returns it to an editable draft with the reason shown.",
      "Starting a new version from a released one still needs Budget BOQ → Approve.",
    ],
  },
  {
    id: "vendor",
    engineId: "vendor",
    label: "Vendor in the directory",
    where: "Procurement → Vendor directory",
    steps: [
      { label: "Add a vendor", resource: "procurement.vendor", action: "create" },
      { label: "Approval stages", stages: true },
    ],
    rules: [
      "Once decided, anyone with Vendors → Approve can still re-status a vendor (e.g. strike one off).",
    ],
  },
  {
    id: "change",
    engineId: "change_order",
    module: "project.change",
    label: "Change order",
    where: "Project → Change Order Register",
    steps: [
      { label: "Raise a change order", resource: "project.change", action: "create" },
      { label: "Approval stages", stages: true },
    ],
    rules: [
      "A project role named on a stage is checked on the change order's own project.",
      "Full-access administrators are the backup on any stage; every such decision is recorded as an override.",
      "Changing who gives a stage also moves change orders already waiting at it; adding, removing or reordering stages affects new ones only.",
    ],
  },
  {
    id: "brief",
    engineId: "brief",
    module: "project.brief",
    label: "Brief",
    where: "Project → Briefs",
    steps: [
      { label: "Fill in and submit for review", resource: "project.brief", action: "update" },
      { label: "Approval stages", stages: true },
    ],
    rules: [
      "Rejecting a stage sends the brief back for changes; submitting it again starts the stages afresh.",
      "Approving the last stage files the brief PDF and, once every brief is approved, moves the project to Brief approved.",
    ],
  },
  {
    id: "brief-revision",
    engineId: "brief_revision",
    module: "project.brief",
    label: "Brief revision (after the Design Freeze)",
    where: "Project → Briefs",
    steps: [
      { label: "Propose, edit and submit a revision", resource: "project.brief", action: "update" },
      { label: "Approval stages", stages: true },
    ],
    rules: [
      "Approving the last stage publishes the draft over the answers and re-files the brief PDF; rejecting returns it to draft.",
    ],
  },
  {
    id: "project",
    label: "Project sign-off",
    where: "Project",
    steps: [
      {
        label: "Finalise the project",
        resource: "project",
        action: "approve",
        rule: "Only once the brief is approved.",
      },
      { label: "Design Freeze (and reopen)", resource: "project", action: "approve" },
    ],
  },
];
