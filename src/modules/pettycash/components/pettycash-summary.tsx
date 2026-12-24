import Link from "next/link";

import { Card, CardContent } from "@/components/ui/card";
import type { PettyCashSummary } from "@/modules/pettycash/analytics";
import { inr } from "@/modules/pettycash/types";

/** Claims at a glance, from summarizePettyCash over the entries the viewer can see. */
export function PettyCashSummaryPanel({
  summary,
  title,
  viewAllHref,
}: {
  summary: PettyCashSummary;
  title: string;
  /** Where "Open" links to; omitted on the claims page itself. */
  viewAllHref?: string;
}) {
  const tiles = [
    { label: "Waiting for approval", total: summary.awaitingApproval },
    { label: "Waiting for payment", total: summary.awaitingPayment },
    { label: "Paid this month", total: summary.paidThisMonth },
  ];

  return (
    <div className="space-y-3">
      <div className="flex items-center justify-between">
        <h2 className="text-lg font-semibold">{title}</h2>
        {viewAllHref && (
          <Link href={viewAllHref} className="text-muted-foreground hover:text-foreground text-sm underline">
            Open
          </Link>
        )}
      </div>
      <div className="grid gap-3 sm:grid-cols-3">
        {tiles.map(({ label, total }) => (
          <Card key={label}>
            <CardContent className="pt-6">
              <div className="text-muted-foreground text-xs font-medium uppercase">{label}</div>
              <div className="mt-1 text-2xl font-semibold">{inr(total.amount)}</div>
              <div className="text-muted-foreground text-xs">
                {total.count} claim{total.count === 1 ? "" : "s"}
              </div>
            </CardContent>
          </Card>
        ))}
      </div>
    </div>
  );
}
