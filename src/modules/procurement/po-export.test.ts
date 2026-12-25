import ExcelJS from "exceljs";
import { describe, expect, it } from "vitest";

import { buildReleasedOrdersWorkbook, buildTrackerWorkbook, type ReleasedOrder } from "@/modules/procurement/po-export";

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

describe("buildTrackerWorkbook", () => {
  it("lists every PO in number order, without a total", async () => {
    const row = {
      id: "1", version_no: 1, status: "issued" as const, project_id: "p", project_code: "SM-1", project_name: "Villa",
      vendor_name: "Balaji", raised_at: "2026-12-01T05:00:00Z", raised_by: "Karthik", issued_at: "2026-12-03T05:00:00Z",
      base: 74000, cgst: 6660, sgst: 6660, igst: 0, tax: 13320, gst_kind: "intra" as const, last_remark: "Half by Friday", remark_count: 1,
      received: 51800, invoiced: 0, goods_done: false, invoice_done: false, approval_status: "approved" as const, stage_label: null, on_hold: null,
    };
    const wb = new ExcelJS.Workbook();
    await wb.xlsx.load(
      await buildTrackerWorkbook([
        { ...row, po_number: "PO-002", status: "cancelled" },
        { ...row, po_number: "PO-001", version_no: 2 },
      ])
    );
    const ws = wb.getWorksheet("PO tracker")!;
    expect((ws.getRow(6).values as unknown[]).slice(1)).toEqual([
      "PO-001 (v2)", 2, "01/12/2026", "Karthik", "SM-1", "Villa", "Balaji", 74000, 6660, 6660, 0, 87320, 51800, 0, "Issued", "Part received", "Not invoiced", "", "03/12/2026", "Half by Friday",
    ]);
    expect(ws.getCell("A7").value).toBe("PO-002");
    expect(ws.rowCount).toBe(7);
  });
});
