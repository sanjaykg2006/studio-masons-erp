import { NextResponse } from "next/server";

import { canAnywhere } from "@/core/rbac/can";
import { listPoTracker } from "@/modules/procurement/order-data";
import { buildTrackerWorkbook } from "@/modules/procurement/po-export";

export const dynamic = "force-dynamic";

/** Download the PO tracker as an Excel file. */
export async function GET() {
  if (!(await canAnywhere("procurement.order", "read"))) {
    return new NextResponse("Not allowed", { status: 403 });
  }
  return new NextResponse(await buildTrackerWorkbook(await listPoTracker()), {
    headers: {
      "Content-Type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      "Content-Disposition": 'attachment; filename="PO tracker.xlsx"',
      "Cache-Control": "no-store",
    },
  });
}
