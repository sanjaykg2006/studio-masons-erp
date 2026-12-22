import Link from "next/link";
import { redirect } from "next/navigation";
import { ArrowLeft } from "lucide-react";

import {
  canSeeFinanceReports,
  getFinanceSummary,
  getInvoiceAgeing,
  getVendorOutstanding,
} from "@/modules/finance/data";
import { FinanceDashboard } from "@/modules/finance/components/finance-dashboard";

/** The Finance reports, across every project the viewer can read invoices on. */
export default async function FinanceReportsPage() {
  if (!(await canSeeFinanceReports())) {
    redirect("/forbidden?resource=finance.invoice&action=read");
  }

  const [summary, vendors, ageing] = await Promise.all([
    getFinanceSummary(),
    getVendorOutstanding(),
    getInvoiceAgeing(),
  ]);

  return (
    <div className="space-y-6">
      <Link
        href="/finance"
        className="text-muted-foreground hover:text-foreground inline-flex items-center gap-1 text-sm"
      >
        <ArrowLeft className="size-4" /> Finance
      </Link>
      <FinanceDashboard summary={summary} vendors={vendors} ageing={ageing} />
    </div>
  );
}
