import { describe, expect, it } from "vitest";

import type { VendorInput } from "@/modules/procurement/types";
import { neededPapers, paperType, validateVendor } from "@/modules/procurement/vendor-papers";

const company: VendorInput = {
  name: "Balaji", type: "supplier", trade: "", contact_name: "", contact_phone: "", contact_email: "", address: "",
  ownership: "company", pan: "abcde1234f", gst: "29ABCDE1234F1Z5", aadhaar_last4: "", no_msme: true, msme_number: "",
  bank_holder: "Balaji", bank_name: "HDFC", bank_account_no: "0012 3456 78901", bank_ifsc: "hdfc0001234",
};
const owner: VendorInput = { ...company, ownership: "proprietorship", aadhaar_last4: "9012" };
const blankBank = { bank_holder: "", bank_name: "", bank_account_no: "", bank_ifsc: "" };

describe("neededPapers", () => {
  it("asks for Aadhaar only from a single owner, and MSME unless there is none", () => {
    expect(neededPapers(company)).toEqual(["pan", "gst", "bank"]);
    expect(neededPapers({ ...owner, no_msme: false })).toEqual(["pan", "gst", "bank", "aadhaar", "msme"]);
  });
});

describe("validateVendor", () => {
  it("accepts a complete vendor", () => {
    expect(validateVendor(company, ["pan", "gst", "bank"])).toBeNull();
    expect(validateVendor(owner, ["pan", "gst", "bank", "aadhaar"])).toBeNull();
  });

  it("names the missing paper", () => {
    expect(validateVendor(company, ["gst", "bank"])).toBe("Attach the PAN card.");
    expect(validateVendor(company, ["pan", "gst"])).toMatch(/cancelled cheque/);
    expect(validateVendor(owner, ["pan", "gst", "bank"])).toMatch(/Aadhaar/);
  });

  it("checks the numbers", () => {
    expect(validateVendor({ ...company, pan: "ABC" }, [])).toMatch(/valid PAN/);
    expect(validateVendor({ ...company, gst: "29ZZZZZ1234F1Z5" }, [])).toMatch(/does not contain this PAN/);
    expect(validateVendor({ ...company, bank_ifsc: "" }, [])).toMatch(/all four/);
    expect(validateVendor({ ...owner, aadhaar_last4: "123456789012" }, ["bank"])).toMatch(/last 4 digits/);
    expect(validateVendor({ ...company, no_msme: false }, ["bank"])).toMatch(/Udyam/);
  });

  it("lets an edit leave saved details blank, but not swap the bank without proof", () => {
    const saved = ["pan", "gst", "bank", "aadhaar"] as const;
    expect(validateVendor({ ...owner, ...blankBank, aadhaar_last4: "" }, [], [...saved])).toBeNull();
    expect(validateVendor(owner, [], [...saved])).toMatch(/cancelled cheque/);
  });
});

describe("paperType", () => {
  it("takes PDFs and photos only", () => {
    expect(paperType("PAN.PDF")).toBe("application/pdf");
    expect(paperType("page.html")).toBeNull();
    expect(paperType("noextension")).toBeNull();
  });
});
