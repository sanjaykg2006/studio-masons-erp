import "server-only";

import { createClient } from "@/core/supabase/server";
import type { ReleasedOrder } from "@/modules/procurement/po-export";
import type { OrderDetail, OrderInvoice, OrderLine, OrderRemark, OrderSummary, OrderVersion, TrackedOrder } from "@/modules/procurement/types";

/** The purchase orders on a project (RLS-gated by procurement.order:read). */
export async function listProjectOrders(projectId: string): Promise<OrderSummary[]> {
  const supabase = await createClient();
  const { data } = await supabase.rpc("list_project_orders", { p_project: projectId });
  return (data ?? []) as OrderSummary[];
}

/** The minimal project details the generated PO document prints in its header.
 *  RLS-gated: readable because the caller already has procurement.order:read here. */
export type OrderProjectHeader = {
  name: string;
  code: string | null;
  client: string | null;
  location: string | null;
};

export async function getOrderProjectHeader(
  projectId: string
): Promise<OrderProjectHeader | null> {
  const supabase = await createClient();
  const { data } = await supabase
    .from("projects")
    .select("name, code, client, location")
    .eq("id", projectId)
    .maybeSingle();
  return (data ?? null) as OrderProjectHeader | null;
}

/** One PO's header + its lines (with received-so-far). */
export async function getOrder(
  orderId: string
): Promise<{ order: OrderDetail; lines: OrderLine[] } | null> {
  const supabase = await createClient();
  const [{ data: header }, { data: lines }, { data: terms }] = await Promise.all([
    supabase.rpc("get_order", { p_order: orderId }),
    supabase.rpc("get_order_lines", { p_order: orderId }),
    supabase.from("procurement_orders").select("billing_branch_id").eq("id", orderId).maybeSingle(),
  ]);
  const order = ((header ?? []) as OrderDetail[])[0];
  if (!order) return null;
  order.billing_branch_id =
    (terms as { billing_branch_id: string | null } | null)?.billing_branch_id ?? null;
  order.wait_reason = null;
  if (order.approval_status === "pending" && !order.can_decide && order.approval_id) {
    const { data: reason } = await supabase.rpc("approval_wait_reason", {
      p_request: order.approval_id,
    });
    order.wait_reason = (reason as string | null) ?? null;
  }
  return { order, lines: (lines ?? []) as OrderLine[] };
}

/** The PO's earlier versions, newest first, with which papers each had. */
export async function listOrderVersions(orderId: string): Promise<OrderVersion[]> {
  const supabase = await createClient();
  const { data } = await supabase.rpc("list_order_versions", { p_order: orderId });
  return (data ?? []) as OrderVersion[];
}

/** Every PO on the projects the caller may see POs of, highest number first. */
export async function listPoTracker(): Promise<TrackedOrder[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("list_po_tracker");
  if (error) throw new Error(`Could not load the PO tracker: ${error.message}`);
  return (data ?? []) as TrackedOrder[];
}

/** Procurement's notes on a PO, newest first. */
export async function listOrderRemarks(orderId: string): Promise<OrderRemark[]> {
  const supabase = await createClient();
  const { data } = await supabase.rpc("list_order_remarks", { p_order: orderId });
  return (data ?? []) as OrderRemark[];
}

export async function canWriteOrderRemarks(): Promise<boolean> {
  const supabase = await createClient();
  const { data } = await supabase.rpc("can_write_order_remarks");
  return data === true;
}

/** The project's released POs with their lines, for the Excel export. */
export async function listReleasedOrders(projectId: string): Promise<ReleasedOrder[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("project_released_orders", { p_project: projectId });
  // An empty file would read as "nothing released", so don't hide a failure.
  if (error) throw new Error(`Could not load the released POs: ${error.message}`);
  return (data ?? []) as ReleasedOrder[];
}

/** One goods receipt on a PO, with what arrived and the bill it was under. */
export type OrderReceipt = {
  id: string;
  received_on: string;
  notes: string | null;
  recorded_by: string | null;
  recorded_name: string | null;
  created_at: string;
  /** A booked Finance invoice, when the receipt was linked to one. */
  invoice_id: string | null;
  invoice_ref: string | null;
  /** A bill number typed in when the invoice was not yet booked. */
  invoice_no: string | null;
  lines: { description: string; unit: string | null; qty_received: number }[];
  /** GRN, challan, then extras. Receipts from before either was required may lack it. */
  files: { id: string; kind: "grn" | "challan" | "extra"; name: string }[];
};

/** The full receipt history for a PO, newest first. */
export async function listOrderReceipts(orderId: string): Promise<OrderReceipt[]> {
  const supabase = await createClient();
  const { data } = await supabase.rpc("list_order_receipts", { p_order: orderId });
  return (data ?? []) as OrderReceipt[];
}

/** Every invoice entered against this PO, newest first. */
export async function listOrderInvoices(orderId: string): Promise<OrderInvoice[]> {
  const supabase = await createClient();
  const { data } = await supabase.rpc("list_order_invoices", { p_order: orderId });
  return (data ?? []) as OrderInvoice[];
}
