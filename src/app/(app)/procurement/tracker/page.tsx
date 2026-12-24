import { requireAnywhere } from "@/core/rbac/can";
import { listPoTracker } from "@/modules/procurement/order-data";
import { PoTracker } from "@/modules/procurement/components/po-tracker";

/** The company-wide PO tracker: one number series across every project. */
export default async function PoTrackerPage() {
  await requireAnywhere("procurement.order", "read");
  return <PoTracker orders={await listPoTracker()} />;
}
