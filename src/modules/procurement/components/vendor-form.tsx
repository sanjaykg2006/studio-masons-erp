"use client";

import { type FormEvent, type ReactNode, useState } from "react";

import { cn } from "@/lib/utils";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import {
  VENDOR_TYPE_LABEL,
  type Vendor,
  type VendorInput,
  type VendorType,
} from "@/modules/procurement/types";
import {
  neededPapers,
  OWNERSHIP_LABEL,
  PAPER_ACCEPT,
  PAPER_LABEL,
  PAPER_TYPE_ERROR,
  paperType,
  validateVendor,
  type PaperKind,
  type VendorOwnership,
} from "@/modules/procurement/vendor-papers";

const field = "border-input bg-background h-9 w-full rounded-md border px-2 text-sm disabled:opacity-50";

/** The form's starting values. Private details are never sent back to it. */
const toInput = (v?: Vendor): VendorInput => ({
  name: v?.name ?? "",
  type: v?.type ?? "supplier",
  trade: v?.trade ?? "",
  contact_name: v?.contact_name ?? "",
  contact_phone: v?.contact_phone ?? "",
  contact_email: v?.contact_email ?? "",
  address: v?.address ?? "",
  ownership: v?.ownership ?? "",
  pan: v?.pan ?? "",
  gst: v?.gst ?? "",
  aadhaar_last4: "",
  no_msme: v?.no_msme ?? false,
  msme_number: "",
  bank_holder: "",
  bank_name: "",
  bank_account_no: "",
  bank_ifsc: "",
});

/** Add or edit a vendor: its details, and the papers that prove them. */
export function VendorForm({
  vendor,
  locked = false,
  pending,
  onSubmit,
  onError,
  onCancel,
}: {
  /** The vendor being edited; omitted when adding one. */
  vendor?: Vendor;
  /** Approved already, and the viewer may not change its papers. */
  locked?: boolean;
  pending: boolean;
  /** Gets the details as JSON under "vendor", and each chosen file under its kind. */
  onSubmit: (formData: FormData) => void;
  onError: (error: string) => void;
  onCancel: () => void;
}) {
  const [form, setForm] = useState<VendorInput>(() => toInput(vendor));
  const [files, setFiles] = useState<Partial<Record<PaperKind, File>>>({});
  const set = (patch: Partial<VendorInput>) => setForm((f) => ({ ...f, ...patch }));
  const saved = vendor?.papers ?? [];
  const needed = neededPapers(form);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    const chosen = needed.filter((k) => files[k]);
    const problem = locked
      ? form.name.trim() ? null : "Enter a vendor name."
      : chosen.some((k) => !paperType(files[k]!.name))
        ? PAPER_TYPE_ERROR
        : validateVendor(form, chosen, saved);
    if (problem) return onError(problem);
    const formData = new FormData();
    formData.set("vendor", JSON.stringify(form));
    if (!locked) for (const k of chosen) formData.set(k, files[k]!);
    onSubmit(formData);
  };

  const text = (key: Exclude<keyof VendorInput, "type" | "ownership" | "no_msme">, label: string, extra: React.ComponentProps<"input"> = {}) => (
    <Labelled label={label}>
      <Input value={form[key]} onChange={(e) => set({ [key]: e.target.value })} {...extra} />
    </Labelled>
  );
  const file = (kind: PaperKind) => (
    <Labelled label={`${PAPER_LABEL[kind]}${saved.includes(kind) ? " (on file; choose a new one to replace it)" : ""}`}>
      <Input
        type="file"
        accept={PAPER_ACCEPT}
        disabled={locked}
        onChange={(e) => setFiles((f) => ({ ...f, [kind]: e.target.files?.[0] }))}
      />
    </Labelled>
  );
  const keep = (kind: PaperKind) => (saved.includes(kind) ? "Saved. Leave blank to keep." : undefined);

  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">{vendor ? `Edit ${vendor.name}` : "New vendor"}</CardTitle>
        <CardDescription>
          {locked
            ? "This vendor is approved, so only someone who approves vendors can change its ownership, tax numbers, bank details or documents."
            : "The name, ownership, tax numbers, bank details and documents are required. Each file can be a PDF or a photo, up to 25 MB."}
        </CardDescription>
      </CardHeader>
      <CardContent>
        <form onSubmit={submit} className="space-y-6" noValidate>
          <Section title="Vendor">
            {text("name", "Vendor name *")}
            <Labelled label="Type">
              <select className={field} value={form.type} onChange={(e) => set({ type: e.target.value as VendorType })}>
                {(Object.keys(VENDOR_TYPE_LABEL) as VendorType[]).map((t) => (
                  <option key={t} value={t}>
                    {VENDOR_TYPE_LABEL[t]}
                  </option>
                ))}
              </select>
            </Labelled>
            {text("trade", "Trade / category")}
            {text("contact_name", "Contact name")}
            {text("contact_phone", "Phone", { type: "tel" })}
            {text("contact_email", "Email", { type: "email" })}
            <Labelled label="Registered address" className="sm:col-span-2 lg:col-span-3">
              <textarea
                value={form.address}
                onChange={(e) => set({ address: e.target.value })}
                rows={2}
                className={cn(field, "h-auto resize-y py-2")}
              />
            </Labelled>
          </Section>

          <Section title="Ownership and tax">
            <Labelled label="Who owns the business? *" className="sm:col-span-2 lg:col-span-3">
              <select
                className={field}
                value={form.ownership}
                disabled={locked}
                onChange={(e) => set({ ownership: e.target.value as VendorOwnership | "" })}
              >
                <option value="">Choose…</option>
                {(Object.keys(OWNERSHIP_LABEL) as VendorOwnership[]).map((o) => (
                  <option key={o} value={o}>
                    {OWNERSHIP_LABEL[o]}
                  </option>
                ))}
              </select>
            </Labelled>
            <Pair>
              {text("pan", "PAN *", { disabled: locked, autoCapitalize: "characters" })}
              {file("pan")}
            </Pair>
            <Pair>
              {text("gst", "GSTIN *", { disabled: locked, autoCapitalize: "characters" })}
              {file("gst")}
            </Pair>
            {needed.includes("aadhaar") && (
              <Pair>
                {text("aadhaar_last4", "Owner's Aadhaar, last 4 digits *", {
                  disabled: locked,
                  inputMode: "numeric",
                  maxLength: 4,
                  autoComplete: "off",
                  placeholder: keep("aadhaar"),
                })}
                {file("aadhaar")}
                <p className="text-muted-foreground text-xs sm:col-span-2">
                  Ask for a masked Aadhaar, which shows only the last 4 digits. The owner can download it from the UIDAI
                  website.
                </p>
              </Pair>
            )}
          </Section>

          <Section title="Bank account">
            {text("bank_holder", "Account holder's name *", { disabled: locked, autoComplete: "off", placeholder: keep("bank") })}
            {text("bank_name", "Bank and branch *", { disabled: locked, autoComplete: "off", placeholder: keep("bank") })}
            {text("bank_account_no", "Account number *", {
              disabled: locked,
              autoComplete: "off",
              inputMode: "numeric",
              placeholder: keep("bank"),
            })}
            {text("bank_ifsc", "IFSC *", {
              disabled: locked,
              autoComplete: "off",
              autoCapitalize: "characters",
              placeholder: keep("bank"),
            })}
            <div className="sm:col-span-2">{file("bank")}</div>
          </Section>

          <Section title="MSME">
            <label className="flex items-center gap-2 text-sm sm:col-span-2 lg:col-span-3">
              <input
                type="checkbox"
                className="size-4"
                checked={form.no_msme}
                disabled={locked}
                onChange={(e) => set({ no_msme: e.target.checked })}
              />
              This vendor has no MSME certificate
            </label>
            {!form.no_msme && (
              <Pair>
                {text("msme_number", "MSME (Udyam) number *", {
                  disabled: locked,
                  autoCapitalize: "characters",
                  placeholder: keep("msme") ?? "UDYAM-KR-03-0012345",
                })}
                {file("msme")}
              </Pair>
            )}
          </Section>

          <div className="flex gap-2">
            <Button type="submit" size="sm" disabled={pending}>
              {pending ? "Saving…" : "Save"}
            </Button>
            <Button type="button" size="sm" variant="outline" disabled={pending} onClick={onCancel}>
              Cancel
            </Button>
          </div>
        </form>
      </CardContent>
    </Card>
  );
}

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <fieldset className="space-y-3">
      <legend className="text-sm font-medium">{title}</legend>
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">{children}</div>
    </fieldset>
  );
}

/** A number and the document that proves it, side by side. */
function Pair({ children }: { children: ReactNode }) {
  return <div className="grid gap-3 sm:col-span-2 sm:grid-cols-2 lg:col-span-3">{children}</div>;
}

function Labelled({ label, className, children }: { label: string; className?: string; children: ReactNode }) {
  return (
    <label className={cn("block min-w-0 space-y-1", className)}>
      <span className="text-muted-foreground text-xs">{label}</span>
      {children}
    </label>
  );
}
