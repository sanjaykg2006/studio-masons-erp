import { describe, expect, it } from "vitest";

import { poGst } from "@/modules/procurement/po-gst";

const KA = "29ABCDE1234F1Z5";
const TN = "33ABCDE1234F1Z5";

describe("poGst", () => {
  it("splits CGST and SGST in the same state, each item at its own rate", () => {
    expect(poGst([{ amount: 1000, gst_pct: 18 }, { amount: 500, gst_pct: 5 }], KA, KA)).toEqual({
      base: 1500, cgst: 102.5, sgst: 102.5, igst: 0, tax: 205, kind: "intra",
    });
  });
  it("is IGST between states", () => {
    expect(poGst([{ amount: 100.05, gst_pct: 18 }], TN, KA)).toMatchObject({ cgst: 0, igst: 18.01, tax: 18.01 });
  });
  it("gives the tax but not the split without a branch", () => {
    expect(poGst([{ amount: 100, gst_pct: 18 }], KA, null)).toMatchObject({ cgst: 0, igst: 0, tax: 18, kind: null });
  });
});
