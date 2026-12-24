// The PO workbooks: a project's released POs with every line behind them, and the
// company-wide tracker. Pure (rows in, file out), so they can be tested by reading
// the file back.
import ExcelJS from "exceljs";

import { indiaDate, indiaDateTime } from "@/lib/india-time";
import { ORDER_STATUS_LABEL, orderProgress, type OrderStatus, type TrackedOrder } from "@/modules/procurement/types";

/** A row from project_released_orders. */
export type ReleasedOrder = {
  po_number: string | null;
  version_no: number;
  status: OrderStatus;
  issued_at: string | null;
  vendor_name: string;
  vendor_gstin: string | null;
  vendor_trade: string | null;
  acceptance_on_file: boolean;
  lines: {
    description: string;
    unit: string | null;
    location: string | null;
    qty_ordered: number;
    rate: number;
    budget_rate: number | null;
    qty_received: number;
  }[];
};

export type ExportProject = { name: string; code: string | null; client: string | null; location: string | null };

/** Rupees with Indian commas: 12,34,567.00 */
const MONEY = "[>=10000000]##\\,##\\,##\\,##0.00;[>=100000]##\\,##\\,##0.00;##,##0.00";
const HEADER_ROW = 5;

type Column = { header: string; width: number; money?: boolean; total?: boolean };

/** A titled sheet with a table under it, and a total under any column that asks for one. */
function addTable(
  wb: ExcelJS.Workbook,
  name: string,
  title: string[],
  columns: Column[],
  rows: (string | number | null)[][],
  empty = "No purchase orders have been released on this project yet."
) {
  const ws = wb.addWorksheet(name, {
    views: [{ state: "frozen", ySplit: HEADER_ROW }],
    pageSetup: { orientation: "landscape", fitToPage: true, fitToWidth: 1, fitToHeight: 0 },
  });
  title.forEach((t, i) => {
    ws.getCell(i + 1, 1).value = t;
    ws.getCell(i + 1, 1).font = i === 0 ? { bold: true, size: 14 } : { color: { argb: "FF666666" } };
  });

  const header = ws.getRow(HEADER_ROW);
  columns.forEach((c, i) => {
    const col = ws.getColumn(i + 1);
    col.width = c.width;
    if (c.money) col.numFmt = MONEY;
    // Indented, so text never runs into the number beside it.
    else col.alignment = { horizontal: "left", indent: i === 0 ? 0 : 1 };
    const cell = header.getCell(i + 1);
    cell.value = c.header;
    cell.font = { bold: true };
    cell.fill = { type: "pattern", pattern: "solid", fgColor: { argb: "FFEDEDED" } };
    cell.alignment = {
      wrapText: true,
      vertical: "middle",
      horizontal: c.money ? "right" : "left",
      indent: c.money || i === 0 ? 0 : 1,
    };
  });
  rows.forEach((r) => ws.addRow(r));

  if (!rows.length) {
    ws.getCell(HEADER_ROW + 1, 1).value = empty;
    return;
  }
  const last = HEADER_ROW + rows.length;
  ws.autoFilter = { from: { row: HEADER_ROW, column: 1 }, to: { row: last, column: columns.length } };
  if (!columns.some((c) => c.total)) return;
  const total = ws.getRow(last + 1);
  total.getCell(1).value = "Total";
  columns.forEach((c, i) => {
    if (!c.total) return;
    const letter = ws.getColumn(i + 1).letter;
    total.getCell(i + 1).value = {
      formula: `SUM(${letter}${HEADER_ROW + 1}:${letter}${last})`,
      result: rows.reduce((sum, r) => sum + Number(r[i] ?? 0), 0),
    };
  });
  total.font = { bold: true };
  total.eachCell({ includeEmpty: true }, (cell) => {
    cell.border = { top: { style: "thin" } };
  });
}

export async function buildReleasedOrdersWorkbook(
  project: ExportProject,
  orders: ReleasedOrder[],
  exportedAt: Date = new Date()
): Promise<ArrayBuffer> {
  const wb = new ExcelJS.Workbook();
  const heading = (what: string) => [
    `${project.code ? `${project.code} · ` : ""}${project.name}: ${what}`,
    [project.client, project.location].filter(Boolean).join(" · "),
    `Exported ${indiaDateTime(exportedAt.toISOString())}. Amounts are in rupees, before GST. Drafts and cancelled POs are left out.`,
  ];
  const sum = (o: ReleasedOrder, f: (l: ReleasedOrder["lines"][number]) => number) =>
    o.lines.reduce((s, l) => s + f(l), 0);

  addTable(
    wb,
    "Released POs",
    heading("released purchase orders"),
    [
      { header: "PO number", width: 14 },
      { header: "Version", width: 9 },
      { header: "Released on", width: 13 },
      { header: "Vendor", width: 32 },
      { header: "GSTIN", width: 20 },
      { header: "Trade", width: 24 },
      { header: "Items", width: 8 },
      { header: "Budget", width: 17, money: true, total: true },
      { header: "PO value", width: 17, money: true, total: true },
      { header: "Goods received", width: 17, money: true, total: true },
      { header: "Still to receive", width: 17, money: true, total: true },
      { header: "Status", width: 12 },
      { header: "Acceptance letter", width: 13 },
    ],
    orders.map((o) => {
      const value = sum(o, (l) => l.qty_ordered * l.rate);
      const received = sum(o, (l) => l.qty_received * l.rate);
      return [
        o.po_number ?? "PO",
        o.version_no,
        o.issued_at ? indiaDate(o.issued_at) : "",
        o.vendor_name,
        o.vendor_gstin ?? "",
        o.vendor_trade ?? "",
        o.lines.length,
        sum(o, (l) => l.qty_ordered * (l.budget_rate ?? 0)),
        value,
        received,
        value - received,
        ORDER_STATUS_LABEL[o.status],
        o.acceptance_on_file ? "Yes" : "No",
      ];
    })
  );

  addTable(
    wb,
    "Items",
    heading("items on released purchase orders"),
    [
      { header: "PO number", width: 14 },
      { header: "Vendor", width: 32 },
      { header: "Item", width: 46 },
      { header: "Location", width: 18 },
      { header: "Unit", width: 9 },
      { header: "Ordered", width: 11 },
      { header: "Received", width: 11 },
      { header: "Balance", width: 11 },
      { header: "Rate", width: 14, money: true },
      { header: "Amount", width: 17, money: true, total: true },
    ],
    orders.flatMap((o) =>
      o.lines.map((l) => [
        o.po_number ?? "PO",
        o.vendor_name,
        l.description,
        l.location ?? "",
        l.unit ?? "",
        l.qty_ordered,
        l.qty_received,
        l.qty_ordered - l.qty_received,
        l.rate,
        l.qty_ordered * l.rate,
      ])
    )
  );

  return (await wb.xlsx.writeBuffer()) as ArrayBuffer;
}

/** Every PO the viewer can see, in number order. Cancelled ones stay, as the record of their number. */
export async function buildTrackerWorkbook(
  orders: TrackedOrder[],
  exportedAt: Date = new Date()
): Promise<ArrayBuffer> {
  const wb = new ExcelJS.Workbook();
  addTable(
    wb,
    "PO tracker",
    ["PO tracker: all projects", "", `Exported ${indiaDateTime(exportedAt.toISOString())}. Amounts are in rupees. CGST, SGST and IGST are blank where the PO's billing branch or a GSTIN is missing.`],
    [
      { header: "PO number", width: 14 },
      { header: "Version", width: 9 },
      { header: "Raised on", width: 13 },
      { header: "Raised by", width: 22 },
      { header: "Project code", width: 14 },
      { header: "Project", width: 32 },
      { header: "Vendor", width: 32 },
      { header: "Base amount", width: 17, money: true },
      { header: "CGST", width: 14, money: true },
      { header: "SGST", width: 14, money: true },
      { header: "IGST", width: 14, money: true },
      { header: "Total with GST", width: 17, money: true },
      { header: "Goods received (before GST)", width: 17, money: true },
      { header: "Invoiced (before GST)", width: 17, money: true },
      { header: "Status", width: 12 },
      { header: "Goods", width: 20 },
      { header: "Invoices", width: 16 },
      { header: "Waiting for", width: 20 },
      { header: "Released on", width: 13 },
      { header: "Latest remark", width: 50 },
    ],
    [...orders].reverse().map((o) => [
      o.po_number,
      o.version_no,
      indiaDate(o.raised_at),
      o.raised_by ?? "",
      o.project_code ?? "",
      o.project_name,
      o.vendor_name,
      o.base,
      o.gst_kind ? o.cgst : null,
      o.gst_kind ? o.sgst : null,
      o.gst_kind ? o.igst : null,
      o.base + o.tax,
      o.received,
      o.invoiced,
      ORDER_STATUS_LABEL[o.status],
      o.issued_at ? orderProgress(o).goods : "",
      o.issued_at ? orderProgress(o).invoice : "",
      o.stage_label ?? "",
      o.issued_at ? indiaDate(o.issued_at) : "",
      o.last_remark ?? "",
    ]),
    "No purchase orders yet."
  );
  return (await wb.xlsx.writeBuffer()) as ArrayBuffer;
}
