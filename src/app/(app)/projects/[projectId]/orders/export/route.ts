import { NextResponse } from "next/server";

import { canOnProject } from "@/core/rbac/can";
import { getOrderProjectHeader, listReleasedOrders } from "@/modules/procurement/order-data";
import { buildReleasedOrdersWorkbook } from "@/modules/procurement/po-export";

export const dynamic = "force-dynamic";

/** Download a project's released POs as an Excel file. */
export async function GET(_request: Request, { params }: { params: Promise<{ projectId: string }> }) {
  const { projectId } = await params;
  if (!(await canOnProject(projectId, "procurement.order", "read"))) {
    return new NextResponse("Not allowed", { status: 403 });
  }
  const [project, orders] = await Promise.all([
    getOrderProjectHeader(projectId),
    listReleasedOrders(projectId),
  ]);
  if (!project) return new NextResponse("Not found", { status: 404 });

  const name = `${project.code ?? project.name} released POs`.replace(/[^\w.\- ]+/g, "_");
  return new NextResponse(await buildReleasedOrdersWorkbook(project, orders), {
    headers: {
      "Content-Type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      "Content-Disposition": `attachment; filename="${name}.xlsx"`,
      "Cache-Control": "no-store",
    },
  });
}
