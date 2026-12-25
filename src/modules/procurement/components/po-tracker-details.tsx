"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useState, useTransition } from "react";

import { indiaDate, indiaDateTime } from "@/lib/india-time";
import { Button } from "@/components/ui/button";
import { ErrorNotice } from "@/components/ui/error-notice";
import { OrderStatusBadge } from "@/modules/procurement/components/order-status-badge";
import { addOrderRemark, loadTrackedOrder, type TrackedOrderDetails } from "@/modules/procurement/order-actions";
import { INVOICE_STATUS_LABEL } from "@/modules/finance/types";
import { orderProgress, poLabel, type TrackedOrder } from "@/modules/procurement/types";

const fmt = (n: number) =>
  n.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const fmtQty = (n: number) => n.toLocaleString("en-IN", { maximumFractionDigits: 2 });

/** Everything about one PO, opened from its row in the tracker. */
export function PoTrackerDetails({
  po,
  canRemark,
  onClose,
}: {
  po: TrackedOrder;
  canRemark: boolean;
  onClose: () => void;
}) {
  const router = useRouter();
  const [details, setDetails] = useState<TrackedOrderDetails | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [remark, setRemark] = useState("");
  const [pending, startTransition] = useTransition();

  useEffect(() => {
    let current = true;
    loadTrackedOrder(po.id).then(
      (res) => {
        if (!current) return;
        if (res.ok) setDetails(res.details);
        else setError(res.error);
      },
      () => current && setError("The details could not be loaded. Close this and try again.")
    );
    return () => {
      current = false;
    };
  }, [po.id]);

  const addRemark = () =>
    startTransition(async () => {
      setError(null);
      const res = await addOrderRemark(po.id, remark);
      if (!res.ok) return setError(res.error);
      setRemark("");
      const fresh = await loadTrackedOrder(po.id);
      if (fresh.ok) setDetails(fresh.details);
      router.refresh();
    });

  const order = details?.order;
  const signedOff = [order?.finance_reviewed_name, order?.director_approved_name].filter(Boolean);
  const facts: [string, string | null | undefined][] = [
    ["Project", [po.project_code, po.project_name].filter(Boolean).join(" · ")],
    ["Raised", `${indiaDate(po.raised_at)}${po.raised_by ? ` by ${po.raised_by}` : ""}`],
    ["Released", po.issued_at ? indiaDate(po.issued_at) : "Not yet"],
    ["Signed off by", [...new Set(signedOff)].join(", ")],
    ["Vendor GSTIN", order?.vendor_gstin],
    ["Vendor contact", [order?.vendor_contact_name, order?.vendor_contact_phone].filter(Boolean).join(" · ")],
    ["Billing branch", order && (details?.branchName ?? "Not chosen")],
    ["Cancelled because", po.status === "cancelled" ? order?.cancel_reason : null],
  ];
  const amounts: [string, number][] = [
    ["Base amount", po.base],
    ...(po.gst_kind === "intra"
      ? ([["CGST", po.cgst], ["SGST", po.sgst]] as [string, number][])
      : po.gst_kind === "inter"
        ? ([["IGST", po.igst]] as [string, number][])
        : ([["GST", po.tax]] as [string, number][])),
    ["Total with GST", po.base + po.tax],
    ["Goods received, before GST", po.received],
    ["Invoiced, before GST", po.invoiced],
  ];

  return (
    <dialog
      ref={(el) => {
        if (el && !el.open) el.showModal();
      }}
      onClose={onClose}
      // A click on the dimmed page around it closes the window.
      onClick={(e) => e.target === e.currentTarget && e.currentTarget.close()}
      aria-label={`${poLabel(po)} details`}
      className="bg-background text-foreground m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-3xl overflow-y-auto rounded-lg border p-0 text-sm shadow-lg backdrop:bg-black/50"
    >
      <div className="space-y-5 p-5">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 className="text-base font-semibold">
              {poLabel(po)} · {po.vendor_name}
            </h2>
            <div className="text-muted-foreground mt-1 flex items-center gap-2 text-xs">
              <OrderStatusBadge status={po.status} />
              {po.stage_label && <span>waiting for {po.stage_label}</span>}
              {po.approval_status === "rejected" && <span>refused</span>}
              {po.status === "issued" && (
                <span>
                  {orderProgress(po).goods} · {orderProgress(po).invoice}
                </span>
              )}
            </div>
          </div>
          <div className="flex gap-2">
            <Button asChild size="sm" variant="outline">
              <Link href={`/projects/${po.project_id}/orders/${po.id}`}>Open PO</Link>
            </Button>
            <Button type="button" size="sm" variant="outline" onClick={onClose}>
              Close
            </Button>
          </div>
        </div>

        {po.on_hold && <p className="text-orange-700 dark:text-orange-400">{po.on_hold}</p>}

        <ErrorNotice error={error} onDismiss={() => setError(null)} />

        <dl className="grid gap-x-6 gap-y-2 sm:grid-cols-2">
          {facts
            .filter(([, value]) => value)
            .map(([label, value]) => (
              <div key={label} className="min-w-0">
                <dt className="text-muted-foreground text-xs">{label}</dt>
                <dd className="break-words">{value}</dd>
              </div>
            ))}
        </dl>

        <div className="border-y py-2">
          <dl>
          {amounts.map(([label, n]) => (
            <div
              key={label}
              className={`flex justify-between gap-4 py-0.5 ${label === "Total with GST" ? "font-semibold" : ""}`}
            >
              <dt>{label}</dt>
              <dd>{fmt(n)}</dd>
            </div>
          ))}
          </dl>
          {!po.gst_kind && (
            <p className="text-muted-foreground pt-1 text-xs">
              GST can&apos;t be split until the PO has a billing branch and both GSTINs are on file.
            </p>
          )}
        </div>

        {!details ? (
          !error && <p className="text-muted-foreground">Loading…</p>
        ) : (
          <>
            <section className="space-y-1">
              <h3 className="font-medium">Items</h3>
              <div className="overflow-x-auto">
                <table className="w-full">
                  <thead>
                    <tr className="text-muted-foreground border-b text-left text-xs">
                      <th className="py-1 pr-3 font-medium">Item</th>
                      {["Ordered", "Received", "Rate", "Amount", "GST %"].map((h) => (
                        <th key={h} className="py-1 pl-3 text-right font-medium">
                          {h}
                        </th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {details.lines.map((l) => (
                      <tr key={l.id} className="border-b last:border-0">
                        <td className="py-1 pr-3">
                          {l.description}
                          {l.location && <span className="text-muted-foreground block text-xs">{l.location}</span>}
                        </td>
                        <td className="py-1 pl-3 text-right whitespace-nowrap">
                          {fmtQty(l.qty_ordered)} {l.unit}
                        </td>
                        <td className="py-1 pl-3 text-right">{fmtQty(l.qty_received)}</td>
                        <td className="py-1 pl-3 text-right">{fmt(l.rate)}</td>
                        <td className="py-1 pl-3 text-right">{fmt(l.amount)}</td>
                        <td className="py-1 pl-3 text-right">{fmtQty(l.gst_pct)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>

            <section className="space-y-1">
              <h3 className="font-medium">Deliveries</h3>
              {details.receipts.length === 0 ? (
                <p className="text-muted-foreground">Nothing received yet.</p>
              ) : (
                <ul className="divide-y">
                  {details.receipts.map((r) => (
                    <li key={r.id} className="py-1.5">
                      <span className="font-medium">{indiaDate(r.received_on)}</span>
                      {r.recorded_name && <span className="text-muted-foreground"> · {r.recorded_name}</span>}
                      <span className="block">
                        {r.lines.map((l) => `${l.description}: ${fmtQty(l.qty_received)} ${l.unit ?? ""}`.trim()).join(", ")}
                      </span>
                    </li>
                  ))}
                </ul>
              )}
            </section>

            <section className="space-y-1">
              <h3 className="font-medium">Invoices</h3>
              {details.invoices.length === 0 ? (
                <p className="text-muted-foreground">No invoices yet.</p>
              ) : (
                <ul className="divide-y">
                  {details.invoices.map((i) => (
                    <li key={i.id} className="flex flex-wrap justify-between gap-x-4 py-1.5">
                      <span>
                        <span className="font-medium">{i.label}</span>
                        <span className="text-muted-foreground"> · {indiaDate(i.vendor_invoice_date)}</span>
                        <span className="text-muted-foreground block text-xs">{INVOICE_STATUS_LABEL[i.status]}</span>
                      </span>
                      <span>{fmt(i.base)}</span>
                    </li>
                  ))}
                </ul>
              )}
            </section>

            <section className="space-y-2">
              <h3 className="font-medium">Remarks</h3>
              {canRemark && (
                <form
                  className="space-y-2"
                  onSubmit={(e) => {
                    e.preventDefault();
                    addRemark();
                  }}
                >
                  <textarea
                    value={remark}
                    onChange={(e) => setRemark(e.target.value)}
                    maxLength={2000}
                    rows={2}
                    placeholder="Add a remark"
                    aria-label="Add a remark"
                    className="border-input bg-background w-full rounded-md border px-3 py-2"
                  />
                  <Button type="submit" size="sm" disabled={pending || !remark.trim()}>
                    {pending ? "Adding…" : "Add remark"}
                  </Button>
                </form>
              )}
              {details.remarks.length === 0 ? (
                <p className="text-muted-foreground">No remarks yet.</p>
              ) : (
                <ul className="divide-y">
                  {details.remarks.map((r) => (
                    <li key={r.id} className="py-1.5">
                      <p className="break-words whitespace-pre-wrap">{r.body}</p>
                      <p className="text-muted-foreground text-xs">
                        {[r.created_name, indiaDateTime(r.created_at)].filter(Boolean).join(" · ")}
                      </p>
                    </li>
                  ))}
                </ul>
              )}
            </section>
          </>
        )}
      </div>
    </dialog>
  );
}
