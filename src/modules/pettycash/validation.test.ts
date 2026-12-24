import { describe, expect, it } from "vitest";

import { validatePettyCash } from "@/modules/pettycash/validation";

describe("validatePettyCash", () => {
  it("accepts a positive amount with a known kind", () => {
    expect(validatePettyCash({ amount: 500, kind: "reimbursement", hasFile: false })).toBeNull();
    expect(validatePettyCash({ amount: 1200, kind: "float", hasFile: false })).toBeNull();
    expect(validatePettyCash({ amount: 90, kind: "expense", hasFile: true })).toBeNull();
  });

  it("requires a positive amount", () => {
    for (const amount of [0, -10, Number.NaN]) {
      expect(validatePettyCash({ amount, kind: "float", hasFile: false })).toBe("Enter an amount.");
    }
  });

  it("rejects an unknown kind", () => {
    expect(validatePettyCash({ amount: 500, kind: "gift", hasFile: true })).toMatch(/reimbursement or a cash float/);
  });

  it("needs a bill for a personal expense only", () => {
    expect(validatePettyCash({ amount: 500, kind: "expense", hasFile: false })).toBe("Attach the bill or receipt.");
  });
});
