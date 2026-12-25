"use client";

import { useMemo, useState } from "react";
import { Download } from "lucide-react";

import { indiaDate } from "@/lib/india-time";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { PoTrackerDetails } from "@/modules/procurement/components/po-tracker-details";
import { OrderStatusBadge } from "@/modules/procurement/components/order-status-badge";
import { ORDER_STATUS_LABEL, orderProgress, poLabel, type OrderStatus, type TrackedOrder } from "@/modules/procurement/types";

const field = "border-input bg-background h-9 rounded-md border px-2 text-sm";
const fmt = (n: number) =>
  n.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

/** Every PO in the company-wide series, highest number first. */
export function PoTracker({ orders, canRemark }: { orders: TrackedOrder[]; canRemark: boolean }) {
  const [openId, setOpenId] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [projectId, setProjectId] = useState("");
  const [status, setStatus] = useState<OrderStatus | "">("");

  const projects = useMemo(
    () => [...new Map(orders.map((o) => [o.project_id, o.project_name]))].sort((a, b) => a[1].localeCompare(b[1])),
    [orders]
  );
  const open = orders.find((o) => o.id === openId);
  const q = search.trim().toLowerCase();
  const shown = orders.filter(
    (o) =>
      (!projectId || o.project_id === projectId) &&
      (!status || o.status === status) &&
      (!q || [poLabel(o), o.vendor_name, o.project_name, o.project_code].some((t) => t?.toLowerCase().includes(q)))
  );

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 className="text-2xl font-semibold tracking-tight">PO tracker</h1>
          <p className="text-muted-foreground">
            Purchase orders from every project you can see. A PO takes the next number when it is
            raised and keeps it, even if it is refused or cancelled. It closes once all goods are received and the full
            value is invoiced. Click a row for its details.
          </p>
        </div>
        {orders.length > 0 && (
          <Button asChild size="sm" variant="outline">
            <a href="/procurement/tracker/export" download>
              <Download className="size-4" /> Export all
            </a>
          </Button>
        )}
      </div>

      <div className="flex flex-col gap-2 sm:flex-row">
        <Input
          placeholder="Search PO number, vendor or project"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          className="sm:max-w-xs"
          aria-label="Search"
        />
        <select className={field} value={projectId} onChange={(e) => setProjectId(e.target.value)} aria-label="Project">
          <option value="">All projects</option>
          {projects.map(([id, name]) => (
            <option key={id} value={id}>
              {name}
            </option>
          ))}
        </select>
        <select
          className={field}
          value={status}
          onChange={(e) => setStatus(e.target.value as OrderStatus | "")}
          aria-label="Status"
        >
          <option value="">All statuses</option>
          {(Object.keys(ORDER_STATUS_LABEL) as OrderStatus[]).map((s) => (
            <option key={s} value={s}>
              {ORDER_STATUS_LABEL[s]}
            </option>
          ))}
        </select>
      </div>

      <Card>
        <CardContent className="pt-6">
          {shown.length === 0 ? (
            <p className="text-muted-foreground text-sm">
              {orders.length === 0 ? "No purchase orders yet." : "No purchase orders match."}
            </p>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead>
                  <tr className="text-muted-foreground border-b text-left text-xs">
                    <th className="py-2 pr-3 font-medium">PO</th>
                    <th className="py-2 pr-3 font-medium">Project</th>
                    <th className="py-2 pr-3 font-medium">Vendor</th>
                    <th className="py-2 pr-3 text-right font-medium">Base amount</th>
                    <th className="py-2 pr-3 text-right font-medium">CGST</th>
                    <th className="py-2 pr-3 text-right font-medium">SGST</th>
                    <th className="py-2 pr-3 text-right font-medium">IGST</th>
                    <th className="py-2 pr-3 text-right font-medium">Total</th>
                    <th className="py-2 pr-3 font-medium">Status</th>
                    <th className="py-2 font-medium">Remarks</th>
                  </tr>
                </thead>
                <tbody>
                  {shown.map((o) => (
                    <tr
                      key={o.id}
                      onClick={() => setOpenId(o.id)}
                      className="hover:bg-muted/50 cursor-pointer border-b last:border-0"
                    >
                      <td className="py-2 pr-3 font-medium whitespace-nowrap">
                        {/* The keyboard's way in; a click anywhere on the row does the same. */}
                        <button type="button" className="hover:underline" aria-haspopup="dialog">
                          {poLabel(o)}
                        </button>
                        <span className="text-muted-foreground block text-xs font-normal">
                          {indiaDate(o.raised_at)}
                        </span>
                      </td>
                      <td className="py-2 pr-3">
                        {o.project_name}
                        {o.project_code && (
                          <span className="text-muted-foreground block text-xs">{o.project_code}</span>
                        )}
                      </td>
                      <td className="py-2 pr-3">{o.vendor_name}</td>
                      <td className="py-2 pr-3 text-right">{fmt(o.base)}</td>
                      {[o.cgst, o.sgst, o.igst].map((n, i) => (
                        <td key={i} className="text-muted-foreground py-2 pr-3 text-right">
                          {n ? fmt(n) : "—"}
                        </td>
                      ))}
                      <td className="py-2 pr-3 text-right font-medium">{fmt(o.base + o.tax)}</td>
                      <td className="py-2 pr-3">
                        <OrderStatusBadge status={o.status} />
                        {(o.stage_label || o.approval_status === "rejected") && (
                          <span className="text-muted-foreground block text-[10px]">
                            {o.stage_label ? `waiting for ${o.stage_label}` : "refused"}
                          </span>
                        )}
                        {o.on_hold && (
                          <span className="block text-[10px] text-orange-700 dark:text-orange-400" title={o.on_hold}>
                            on hold
                          </span>
                        )}
                        {o.status === "issued" && (
                          <span className="text-muted-foreground block text-[10px] whitespace-nowrap">
                            {orderProgress(o).goods}
                            <span className="block">{orderProgress(o).invoice}</span>
                          </span>
                        )}
                      </td>
                      <td className="text-muted-foreground max-w-48 py-2 text-xs">
                        <span className="line-clamp-2 break-words">{o.last_remark ?? "—"}</span>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </CardContent>
      </Card>

      {open && (
        <PoTrackerDetails key={open.id} po={open} canRemark={canRemark} onClose={() => setOpenId(null)} />
      )}
    </div>
  );
}
