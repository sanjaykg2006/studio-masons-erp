import { requireAnywhere } from "@/core/rbac/can";
import { canWriteOrderRemarks, listPoTracker } from "@/modules/procurement/order-data";
import { PoTracker } from "@/modules/procurement/components/po-tracker";

/** The company-wide PO tracker: one number series across every project. */
export default async function PoTrackerPage() {
  await requireAnywhere("procurement.order", "read");
  const [orders, canRemark] = await Promise.all([listPoTracker(), canWriteOrderRemarks()]);
  return <PoTracker orders={orders} canRemark={canRemark} />;
}
