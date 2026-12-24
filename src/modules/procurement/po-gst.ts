// A PO's GST from its items and the two GSTINs. Mirrors public.order_gst (0122),
// for screens that show the tax before the PO is saved.

export const DEFAULT_GST_PCT = 18;

export type PoGst = {
  base: number;
  cgst: number;
  sgst: number;
  igst: number;
  tax: number;
  /** Same state: CGST + SGST. Different states: IGST. Null when the billing
   * branch or either GSTIN is missing, so the tax can't be split. */
  kind: "intra" | "inter" | null;
};

const stateOf = (gstin: string | null | undefined) => /^\d{2}/.exec(gstin ?? "")?.[0] ?? null;

/** To the paisa, halves up, without 1.005 slipping to 1.00. */
const paise = (n: number) => Math.round(Number((n * 100).toPrecision(14))) / 100;

export function poGst(
  lines: { amount: number; gst_pct: number }[],
  vendorGstin: string | null | undefined,
  branchGstin: string | null | undefined
): PoGst {
  const vendor = stateOf(vendorGstin);
  const branch = stateOf(branchGstin);
  const kind = !vendor || !branch ? null : vendor === branch ? "intra" : "inter";
  const base = lines.reduce((s, l) => s + l.amount, 0);
  const half = paise(lines.reduce((s, l) => s + paise((l.amount * l.gst_pct) / 200), 0));
  const whole = paise(lines.reduce((s, l) => s + paise((l.amount * l.gst_pct) / 100), 0));
  return {
    base,
    cgst: kind === "intra" ? half : 0,
    sgst: kind === "intra" ? half : 0,
    igst: kind === "inter" ? whole : 0,
    tax: kind === "intra" ? paise(half * 2) : whole,
    kind,
  };
}
