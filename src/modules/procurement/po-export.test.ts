import ExcelJS from "exceljs";
import { describe, expect, it } from "vitest";

import { buildReleasedOrdersWorkbook, type ReleasedOrder } from "@/modules/procurement/po-export";

const project = { name: "Villa", code: "SM-1", client: "Mr. K", location: null };
const order = (over: Partial<ReleasedOrder>): ReleasedOrder => ({
  po_number: "PO-001", version_no: 1, status: "issued", issued_at: "2026-12-01T20:00:00Z",
  vendor_name: "Balaji", vendor_gstin: "29ABCDE1234F1Z5", vendor_trade: "Cement", acceptance_on_file: true,
  lines: [{ description: "Cement", unit: "bag", location: null, qty_ordered: 200, rate: 370, budget_rate: 380, qty_received: 140 }],
  ...over,
});
const read = async (orders: ReleasedOrder[]) => {
  const wb = new ExcelJS.Workbook();
  await wb.xlsx.load(await buildReleasedOrdersWorkbook(project, orders));
  return wb;
};

describe("buildReleasedOrdersWorkbook", () => {
  it("writes a row per PO, with totals", async () => {
    const wb = await read([order({}), order({ po_number: "PO-002", status: "closed", issued_at: null })]);
    const ws = wb.getWorksheet("Released POs")!;
    expect(ws.getCell("A1").value).toBe("SM-1 · Villa: released purchase orders");
    // 1 Dec, 20:00 UTC is already 2 Dec in India.
    expect((ws.getRow(6).values as unknown[]).slice(1)).toEqual([
      "PO-001", 1, "02/12/2026", "Balaji", "29ABCDE1234F1Z5", "Cement", 1, 76000, 74000, 51800, 22200, "Issued", "Yes",
    ]);
    expect(ws.getCell("I8").value).toEqual({ formula: "SUM(I6:I7)", result: 148000 });
  });

  it("lists every item on a second sheet", async () => {
    const ws = (await read([order({})])).getWorksheet("Items")!;
    expect((ws.getRow(6).values as unknown[]).slice(1)).toEqual([
      "PO-001", "Balaji", "Cement", "", "bag", 200, 140, 60, 370, 74000,
    ]);
  });

  it("says so when nothing has been released", async () => {
    const ws = (await read([])).getWorksheet("Released POs")!;
    expect(ws.getCell("A6").value).toMatch(/No purchase orders have been released/);
  });
});
