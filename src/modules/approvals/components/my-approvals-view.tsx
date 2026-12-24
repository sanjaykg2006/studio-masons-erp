"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useState, useTransition } from "react";
import { Check, X } from "lucide-react";

import { cn } from "@/lib/utils";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { ErrorNotice } from "@/components/ui/error-notice";
import { STALE_DAYS } from "@/modules/access/waiting";
import {
  decidedOnOwnPage,
  type ApprovalField,
  type ApprovalLine,
  type MyApprovalRow,
} from "@/modules/approvals/types";
import {
  decideAdvance,
  decideEarlyRetention,
  decideInvoice,
  decidePayment,
} from "@/modules/finance/actions";
import { inr } from "@/modules/finance/types";
import { decidePettyCash } from "@/modules/pettycash/actions";
import { decideVendor } from "@/modules/procurement/actions";
import { VendorPapersButton } from "@/modules/procurement/components/vendor-papers";
import { decideBudget } from "@/modules/procurement/budget-actions";
import { decideIntent } from "@/modules/procurement/intent-actions";
import { decideOrder } from "@/modules/procurement/order-actions";
import { decideChangeRequest } from "@/modules/projects/actions";

type Result = { ok: true } | { ok: false; error: string };

/** The same action the item's own page uses, so both record it the same way. */
function decide(a: MyApprovalRow, approve: boolean, note: string): Promise<Result> {
  const project = a.project_id ?? "";
  switch (a.flow_id) {
    case "vendor":
      return decideVendor(a.id, approve, note);
    case "pettycash":
      return decidePettyCash(a.id, approve, note);
    case "order":
      return decideOrder(project, a.item_id, a.id, approve, note);
    case "intent":
      return decideIntent(project, a.id, approve, note);
    case "budget":
      return decideBudget(project, a.id, approve, note);
    case "invoice":
      return decideInvoice(project, a.id, approve, note);
    case "payment":
      return decidePayment(project, a.id, approve, note);
    case "advance":
      return decideAdvance(project, a.id, approve, note);
    case "retention_early":
      return decideEarlyRetention(project, a.id, approve, note);
    case "change_order":
      return decideChangeRequest(project, a.id, approve, note);
    default:
      return Promise.resolve({ ok: false, error: "Open the item to decide this one." });
  }
}

const day = (d: string) =>
  new Date(`${d.slice(0, 10)}T00:00:00Z`).toLocaleDateString("en-IN", {
    day: "numeric",
    month: "short",
    year: "numeric",
    timeZone: "UTC",
  });

function fieldText(f: ApprovalField): string {
  if (f.kind === "money") return inr(Number(f.value));
  if (f.kind === "date") return day(String(f.value));
  return String(f.value);
}

export function MyApprovalsView({ items }: { items: MyApprovalRow[] }) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [error, setError] = useState<string | null>(null);
  /** The item being turned down, and why. */
  const [rejecting, setRejecting] = useState<{ id: string; note: string } | null>(null);

  const run = (a: MyApprovalRow, approve: boolean, note: string) =>
    startTransition(async () => {
      setError(null);
      const res = await decide(a, approve, note);
      if (res.ok) setRejecting(null);
      else setError(res.error);
      // Also after a failure: someone else may have decided it already.
      router.refresh();
    });

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">Waiting for you</h1>
        <p className="text-muted-foreground">
          Everything you are being asked to approve, longest wait first.
        </p>
      </div>

      <ErrorNotice error={error} onDismiss={() => setError(null)} />

      {items.length === 0 && (
        <p className="text-muted-foreground text-sm">Nothing is waiting for you.</p>
      )}

      <div className="space-y-3">
        {items.map((a) => (
          <Card key={a.id}>
            <CardContent className="space-y-4 text-sm">
              <div className="flex flex-wrap items-start justify-between gap-2">
                <div className="min-w-0">
                  <p className="font-medium">{a.flow_label}</p>
                  <p className="text-muted-foreground text-xs">
                    {a.project_label && `${a.project_label} · `}
                    Raised by {a.requester_name ?? "—"} · {a.stage_label}
                    {a.stage_count > 1 && ` (step ${a.stage_no} of ${a.stage_count})`}
                    {" · "}
                    <span
                      className={cn(
                        a.days_waiting >= STALE_DAYS && "font-medium text-red-700 dark:text-red-400"
                      )}
                    >
                      {a.days_waiting === 0
                        ? "waiting since today"
                        : `waiting ${a.days_waiting} day${a.days_waiting === 1 ? "" : "s"}`}
                    </span>
                  </p>
                </div>
                {a.href && (
                  <Link href={a.href} className="shrink-0 text-xs underline underline-offset-2">
                    Open →
                  </Link>
                )}
              </div>

              <dl className="grid gap-x-6 gap-y-2 sm:grid-cols-2 lg:grid-cols-3">
                {a.details.fields.map((f) => (
                  <div key={f.label} className="min-w-0">
                    <dt className="text-muted-foreground text-xs">{f.label}</dt>
                    <dd
                      className={cn(
                        "break-words whitespace-pre-line",
                        f.kind === "warning" && "font-medium text-amber-700 dark:text-amber-400"
                      )}
                    >
                      {fieldText(f)}
                    </dd>
                  </div>
                ))}
              </dl>

              {a.details.lines.length > 0 && <Lines lines={a.details.lines} />}

              {a.flow_id === "vendor" && (
                <VendorPapersButton of="vendor" id={a.item_id} label="Check bank & documents" />
              )}

              {decidedOnOwnPage(a.flow_id) ? (
                <p className="text-muted-foreground text-xs">
                  {a.href
                    ? "Open it to read the answers and decide."
                    : "You don't have access to this project's briefs yet. Ask an administrator for it, so you can read the answers and decide."}
                </p>
              ) : rejecting?.id === a.id ? (
                <form
                  className="space-y-2"
                  onSubmit={(e) => {
                    e.preventDefault();
                    run(a, false, rejecting.note);
                  }}
                >
                  <label className="block space-y-1">
                    <span className="text-xs font-medium">Reason for rejecting</span>
                    <textarea
                      autoFocus
                      rows={2}
                      value={rejecting.note}
                      onChange={(e) => setRejecting({ id: a.id, note: e.target.value })}
                      placeholder="What needs to change"
                      className="border-input bg-background w-full rounded-md border px-3 py-2 text-sm"
                    />
                  </label>
                  <div className="flex gap-2">
                    <Button type="submit" size="sm" variant="destructive" disabled={pending}>
                      Reject
                    </Button>
                    <Button
                      type="button"
                      size="sm"
                      variant="ghost"
                      disabled={pending}
                      onClick={() => setRejecting(null)}
                    >
                      Go back
                    </Button>
                  </div>
                </form>
              ) : (
                <div className="flex gap-2">
                  <Button size="sm" disabled={pending} onClick={() => run(a, true, "")}>
                    <Check className="size-4" /> Approve
                  </Button>
                  <Button
                    size="sm"
                    variant="outline"
                    disabled={pending}
                    onClick={() => setRejecting({ id: a.id, note: "" })}
                  >
                    <X className="size-4" /> Reject
                  </Button>
                </div>
              )}
            </CardContent>
          </Card>
        ))}
      </div>
    </div>
  );
}

/** What is being bought or budgeted; only the columns this kind of item has. */
function Lines({ lines }: { lines: ApprovalLine[] }) {
  const has = (k: "qty" | "rate" | "amount") => lines.some((l) => l[k] != null);
  const num = "py-1.5 pl-3 text-right whitespace-nowrap";
  return (
    <div className="overflow-x-auto">
      <table className="w-full text-xs">
        <thead className="text-muted-foreground border-b text-left">
          <tr>
            <th className="py-1.5 font-medium">Item</th>
            {has("qty") && <th className={cn(num, "font-medium")}>Quantity</th>}
            {has("rate") && <th className={cn(num, "font-medium")}>Rate</th>}
            {has("amount") && <th className={cn(num, "font-medium")}>Amount</th>}
          </tr>
        </thead>
        <tbody>
          {lines.map((l, i) => (
            <tr key={i} className="border-b last:border-0">
              <td className="py-1.5">{l.description}</td>
              {has("qty") && (
                <td className={num}>
                  {l.qty?.toLocaleString("en-IN")} {l.unit}
                </td>
              )}
              {has("rate") && <td className={num}>{l.rate != null && inr(l.rate)}</td>}
              {has("amount") && <td className={num}>{l.amount != null && inr(l.amount)}</td>}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
