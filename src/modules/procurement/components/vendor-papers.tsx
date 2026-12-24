"use client";

import { useState, useTransition } from "react";
import { FileText } from "lucide-react";

import { Button } from "@/components/ui/button";
import { ErrorNotice } from "@/components/ui/error-notice";
import { getVendorFileUrl, getVendorPapers } from "@/modules/procurement/actions";
import {
  neededPapers,
  OWNERSHIP_LABEL,
  PAPER_KINDS,
  PAPER_LABEL,
  type PapersOf,
  type VendorPapers,
} from "@/modules/procurement/vendor-papers";

/**
 * "Vendor documents": the bank details and files, loaded only when asked for.
 * Show it to people who may see them; the database refuses everyone else.
 */
export function VendorPapersButton({ of, id, label = "Bank & documents" }: { of: PapersOf; id: string; label?: string }) {
  const [pending, startTransition] = useTransition();
  const [error, setError] = useState<string | null>(null);
  const [papers, setPapers] = useState<VendorPapers | null>(null);

  const open = () =>
    startTransition(async () => {
      setError(null);
      const res = await getVendorPapers(of, id);
      if (res.ok) setPapers(res.papers);
      else setError(res.error);
    });

  return (
    <>
      <Button type="button" size="sm" variant="outline" disabled={pending} onClick={open}>
        <FileText className="size-4" /> {pending && !papers ? "Opening…" : label}
      </Button>
      <ErrorNotice error={error} onDismiss={() => setError(null)} />
      {papers && <PapersDialog papers={papers} onClose={() => setPapers(null)} />}
    </>
  );
}

function PapersDialog({ papers: p, onClose }: { papers: VendorPapers; onClose: () => void }) {
  const [pending, startTransition] = useTransition();
  // Shown in here: a notice on the page would sit behind this window.
  const [error, setError] = useState<string | null>(null);
  const needed = neededPapers({ ownership: p.ownership ?? "", no_msme: p.no_msme });
  const facts: [string, string | null][] = [
    ["Owned by", p.ownership && OWNERSHIP_LABEL[p.ownership]],
    ["PAN", p.pan],
    ["GSTIN", p.gst],
    ["Account holder", p.bank_holder],
    ["Bank", p.bank_name],
    ["Account number", p.bank_account_no],
    ["IFSC", p.bank_ifsc],
    ["Aadhaar", p.aadhaar_last4 && `XXXX XXXX ${p.aadhaar_last4}`],
    ["MSME", p.no_msme ? "No certificate" : p.msme_number],
  ];

  return (
    <dialog
      ref={(el) => {
        if (el && !el.open) el.showModal();
      }}
      onClose={onClose}
      aria-label={`${p.name}: documents`}
      className="bg-background text-foreground m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-lg space-y-4 overflow-y-auto rounded-lg border p-5 text-left text-sm whitespace-normal shadow-lg backdrop:bg-black/50"
    >
      <h2 className="text-base font-semibold">{p.name}</h2>
      <dl className="grid gap-x-6 gap-y-2 sm:grid-cols-2">
        {facts
          .filter(([, value]) => value)
          .map(([label, value]) => (
            <div key={label} className="min-w-0">
              <dt className="text-muted-foreground text-xs">{label}</dt>
              <dd className="break-words">{value}</dd>
            </div>
          ))}
      </dl>
      <ul className="divide-y border-y">
        {PAPER_KINDS.filter((k) => needed.includes(k) || p.files[k]).map((k) => (
          <li key={k} className="flex items-center justify-between gap-3 py-2">
            <span>{PAPER_LABEL[k]}</span>
            {p.files[k] ? (
              <Button
                type="button"
                size="sm"
                variant="outline"
                disabled={pending}
                aria-label={`Open ${PAPER_LABEL[k]}`}
                onClick={() =>
                  startTransition(async () => {
                    setError(null);
                    const res = await getVendorFileUrl(p.vendor_id, k);
                    if (res.ok) window.open(res.url, "_blank", "noopener");
                    else setError(res.error);
                  })
                }
              >
                Open
              </Button>
            ) : (
              <span className="text-xs font-medium text-amber-700 dark:text-amber-400">Missing</span>
            )}
          </li>
        ))}
      </ul>
      {error && (
        <p role="alert" className="text-destructive font-medium">
          {error}
        </p>
      )}
      <Button type="button" size="sm" onClick={onClose}>
        Close
      </Button>
    </dialog>
  );
}
