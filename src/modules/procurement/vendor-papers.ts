// The papers a vendor comes with, and the rules for them. Pure, so the form can
// check before uploading anything; save_vendor (0117) enforces the same rules.
import type { VendorInput } from "@/modules/procurement/types";

export type VendorOwnership = "proprietorship" | "partnership" | "llp" | "company" | "other";

export const OWNERSHIP_LABEL: Record<VendorOwnership, string> = {
  proprietorship: "One individual (proprietorship)",
  partnership: "Partnership",
  llp: "LLP",
  company: "Company (Pvt Ltd or Ltd)",
  other: "Other (trust, society, HUF)",
};

export const PAPER_KINDS = ["pan", "gst", "bank", "aadhaar", "msme"] as const;
export type PaperKind = (typeof PAPER_KINDS)[number];

export const PAPER_LABEL: Record<PaperKind, string> = {
  pan: "PAN card",
  gst: "GSTIN certificate",
  bank: "Cancelled cheque or cheque book page",
  aadhaar: "Aadhaar (masked copy)",
  msme: "MSME certificate",
};

/** What a paper may be. The value is what it is stored and opened as. */
const PAPER_TYPES: Record<string, string> = {
  pdf: "application/pdf",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  png: "image/png",
  webp: "image/webp",
  heic: "image/heic",
};
export const PAPER_ACCEPT = Object.keys(PAPER_TYPES).map((e) => `.${e}`).join(",");
export const PAPER_TYPE_ERROR = "Vendor documents must be a PDF or a photo (JPG, PNG, WEBP or HEIC).";

export function paperType(fileName: string): string | null {
  return PAPER_TYPES[fileName.split(".").pop()?.toLowerCase() ?? ""] ?? null;
}

/** Everything on file for one vendor (from vendor_papers). */
export type VendorPapers = {
  vendor_id: string;
  name: string;
  ownership: VendorOwnership | null;
  pan: string | null;
  gst: string | null;
  aadhaar_last4: string | null;
  no_msme: boolean;
  msme_number: string | null;
  bank_holder: string | null;
  bank_name: string | null;
  bank_account_no: string | null;
  bank_ifsc: string | null;
  /** File name by kind, for the ones on file. */
  files: Partial<Record<PaperKind, string>>;
};

/** Where the papers are being opened from: the vendor, or something being paid. */
export type PapersOf = "vendor" | "order" | "payment" | "retention";

/** Which papers this vendor must have. */
export function neededPapers(input: Pick<VendorInput, "ownership" | "no_msme">): PaperKind[] {
  return PAPER_KINDS.filter(
    (k) =>
      (k !== "aadhaar" || input.ownership === "proprietorship") && (k !== "msme" || !input.no_msme)
  );
}

const code = (s: string) => s.replace(/\s/g, "").toUpperCase();

/**
 * The first thing wrong with the form, or null. `saved` is what is already on
 * file when editing: those details may be left blank to keep them.
 */
export function validateVendor(
  input: VendorInput,
  chosen: PaperKind[],
  saved: PaperKind[] = []
): string | null {
  if (!input.name.trim()) return "Enter a vendor name.";
  if (!input.ownership) return "Choose who owns the business.";

  const pan = code(input.pan);
  if (!/^[A-Z]{5}\d{4}[A-Z]$/.test(pan)) return "Enter a valid PAN, like ABCDE1234F.";
  const gst = code(input.gst);
  if (!/^\d{2}[A-Z]{5}\d{4}[A-Z][0-9A-Z]{3}$/.test(gst)) return "Enter a valid GSTIN, like 29ABCDE1234F1Z5.";
  if (gst.slice(2, 12) !== pan) return "The GSTIN does not contain this PAN. Check both numbers.";

  const bank = [input.bank_holder, input.bank_name, input.bank_account_no, input.bank_ifsc].map((s) => s.trim());
  if (bank.some(Boolean) || !saved.includes("bank")) {
    if (!bank.every(Boolean)) return "Fill in all four bank details.";
    if (!/^\d{9,18}$/.test(code(input.bank_account_no)))
      return "Enter a valid bank account number (9 to 18 digits).";
    if (!/^[A-Z]{4}0[A-Z0-9]{6}$/.test(code(input.bank_ifsc))) return "Enter a valid IFSC, like HDFC0001234.";
    if (!chosen.includes("bank"))
      return "Attach the cancelled cheque or cheque book page for this bank account.";
  }

  if (input.ownership === "proprietorship") {
    const last4 = input.aadhaar_last4.trim();
    if ((last4 || !saved.includes("aadhaar")) && !/^\d{4}$/.test(last4))
      return "Enter only the last 4 digits of the Aadhaar number.";
  }
  if (!input.no_msme) {
    const msme = code(input.msme_number);
    if ((msme || !saved.includes("msme")) && !/^UDYAM-[A-Z]{2}-\d{2}-\d{7}$/.test(msme))
      return "Enter the MSME (Udyam) number, like UDYAM-KR-03-0012345, or tick that there is no certificate.";
  }

  const missing = neededPapers(input).find((k) => !chosen.includes(k) && !saved.includes(k));
  return missing ? `Attach the ${PAPER_LABEL[missing]}.` : null;
}
