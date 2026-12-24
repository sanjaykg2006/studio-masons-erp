"use client";

import { useRouter } from "next/navigation";
import { Fragment, useState, useTransition } from "react";
import { Check, Pause, Pencil, Play, Plus, Trash2, X } from "lucide-react";

import { sendWithFiles } from "@/core/uploads/client";
import { cn } from "@/lib/utils";
import type { RejectionNote } from "@/modules/access/rejection-notes";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { ErrorNotice } from "@/components/ui/error-notice";
import {
  VENDOR_STATUS_LABEL,
  VENDOR_TYPE_LABEL,
  type Vendor,
  type VendorStatus,
} from "@/modules/procurement/types";
import {
  createVendor,
  decideVendor,
  deleteVendor,
  setVendorActive,
  setVendorStatus,
  updateVendor,
} from "@/modules/procurement/actions";
import { VendorForm } from "@/modules/procurement/components/vendor-form";
import { VendorPapersButton } from "@/modules/procurement/components/vendor-papers";
import { neededPapers } from "@/modules/procurement/vendor-papers";

const STATUS_TONE: Record<VendorStatus, string> = {
  draft: "bg-amber-500/15 text-amber-700 dark:text-amber-400",
  approved: "bg-emerald-500/15 text-emerald-700 dark:text-emerald-400",
  rejected: "bg-muted text-muted-foreground",
};

const papersComplete = (v: Vendor) =>
  v.ownership !== null &&
  neededPapers({ ownership: v.ownership, no_msme: v.no_msme }).every((k) => v.papers.includes(k));

export function VendorDirectory({
  vendors,
  canCreate,
  canUpdate,
  canApprove,
  canDelete,
  rejections,
}: {
  vendors: Vendor[];
  canCreate: boolean;
  canUpdate: boolean;
  canApprove: boolean;
  canDelete: boolean;
  /** Why each rejected vendor was turned down, by vendor id. */
  rejections: Record<string, RejectionNote>;
}) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [error, setError] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [editing, setEditing] = useState<string | null>(null);

  const run = (
    fn: () => Promise<{ ok: true } | { ok: false; error: string }>,
    after?: () => void
  ) =>
    startTransition(async () => {
      setError(null);
      const res = await fn();
      if (!res.ok) setError(res.error);
      else {
        after?.();
        router.refresh();
      }
    });

  const remove = (v: Vendor) => {
    if (!confirm(`Remove vendor "${v.name}" from the directory?`)) return;
    run(() => deleteVendor(v.id));
  };

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 className="text-2xl font-semibold tracking-tight">Vendor directory</h1>
          <p className="text-muted-foreground">
            The company&apos;s suppliers, subcontractors and service providers. A new
            vendor stays <span className="font-medium">Pending</span> until it is
            approved.
          </p>
        </div>
        {canCreate && (
          <Button
            size="sm"
            onClick={() => {
              setAdding((a) => !a);
              setEditing(null);
            }}
          >
            <Plus className="size-4" /> Add vendor
          </Button>
        )}
      </div>

      <ErrorNotice error={error} onDismiss={() => setError(null)} />

      {adding && canCreate && (
        <VendorForm
          pending={pending}
          onCancel={() => setAdding(false)}
          onError={setError}
          onSubmit={(fd) => run(() => sendWithFiles(fd, createVendor), () => setAdding(false))}
        />
      )}

      <Card>
        <CardContent className="pt-6">
          {vendors.length === 0 ? (
            <p className="text-muted-foreground text-sm">No vendors yet.</p>
          ) : (
            <table className="w-full text-sm">
              <thead>
                <tr className="text-muted-foreground border-b text-left">
                  <th className="py-2 font-medium">Vendor</th>
                  <th className="py-2 font-medium">Type</th>
                  <th className="py-2 font-medium">Trade</th>
                  <th className="py-2 font-medium">Contact</th>
                  <th className="py-2 font-medium">Status</th>
                  <th className="py-2" />
                </tr>
              </thead>
              <tbody>
                {vendors.map((v) => (
                  <Fragment key={v.id}>
                    <tr className="border-b last:border-0">
                      <td className="py-2">
                        <span className="font-medium">{v.name}</span>
                        {v.projects.length > 0 && (
                          <span className="text-muted-foreground block text-[11px]">
                            On: {v.projects.join(", ")}
                          </span>
                        )}
                        {!papersComplete(v) && (
                          <span className="block text-[11px] text-amber-700 dark:text-amber-400">
                            Documents missing
                          </span>
                        )}
                      </td>
                      <td className="text-muted-foreground py-2">{VENDOR_TYPE_LABEL[v.type]}</td>
                      <td className="text-muted-foreground py-2">{v.trade ?? "—"}</td>
                      <td className="text-muted-foreground py-2">
                        {v.contact_name ?? v.contact_phone ?? v.contact_email ?? "—"}
                      </td>
                      <td className="py-2">
                        <span
                          className={cn(
                            "rounded-full px-2 py-0.5 text-[10px] font-medium",
                            STATUS_TONE[v.status]
                          )}
                          title={
                            v.status === "approved" && v.approved_by_name
                              ? `Approved by ${v.approved_by_name}`
                              : undefined
                          }
                        >
                          {VENDOR_STATUS_LABEL[v.status]}
                        </span>
                        {!v.active && (
                          <span className="bg-muted text-muted-foreground ml-1 rounded-full px-2 py-0.5 text-[10px] font-medium">
                            Inactive
                          </span>
                        )}
                        {v.status === "draft" && v.stage_label && (
                          <span className="text-muted-foreground block text-[10px]">
                            waiting for {v.stage_label}
                          </span>
                        )}
                        {v.status === "rejected" && rejections[v.id]?.note && (
                          <span className="text-destructive block text-[10px]">
                            “{rejections[v.id].note}”
                          </span>
                        )}
                      </td>
                      <td className="py-2">
                        <div className="flex items-center justify-end gap-1">
                          {v.can_see_papers && <VendorPapersButton of="vendor" id={v.id} />}
                          {/* Waiting on its approval stages: decided there. */}
                          {v.status === "draft" && v.can_approve && v.approval_id && (
                            <>
                              <button
                                type="button"
                                disabled={pending}
                                onClick={() => run(() => decideVendor(v.approval_id!, true, ""))}
                                className="text-muted-foreground hover:text-emerald-600"
                                title={v.stage_label ? `Give: ${v.stage_label}` : "Approve"}
                                aria-label={`Approve ${v.name}`}
                              >
                                <Check className="size-4" />
                              </button>
                              <button
                                type="button"
                                disabled={pending}
                                onClick={() => {
                                  const note = prompt(`Reject "${v.name}" — reason?`);
                                  if (note === null) return;
                                  run(() => decideVendor(v.approval_id!, false, note));
                                }}
                                className="text-muted-foreground hover:text-destructive"
                                title="Reject"
                                aria-label={`Reject ${v.name}`}
                              >
                                <X className="size-4" />
                              </button>
                            </>
                          )}
                          {/* Already decided: Finance may still re-status it. */}
                          {canApprove && v.status === "rejected" && (
                            <button
                              type="button"
                              disabled={pending}
                              onClick={() => run(() => setVendorStatus(v.id, "approved"))}
                              className="text-muted-foreground hover:text-emerald-600"
                              title="Approve"
                              aria-label={`Approve ${v.name}`}
                            >
                              <Check className="size-4" />
                            </button>
                          )}
                          {canApprove && v.status === "approved" && (
                            <button
                              type="button"
                              disabled={pending}
                              onClick={() => run(() => setVendorStatus(v.id, "rejected"))}
                              className="text-muted-foreground hover:text-destructive"
                              title="Reject"
                              aria-label={`Reject ${v.name}`}
                            >
                              <X className="size-4" />
                            </button>
                          )}
                          {canApprove && v.status === "approved" && (
                            <button
                              type="button"
                              disabled={pending}
                              onClick={() => run(() => setVendorActive(v.id, !v.active))}
                              className="text-muted-foreground hover:text-foreground"
                              title={v.active ? "Set inactive (hide from new POs)" : "Set active again"}
                              aria-label={v.active ? `Set ${v.name} inactive` : `Set ${v.name} active`}
                            >
                              {v.active ? <Pause className="size-4" /> : <Play className="size-4" />}
                            </button>
                          )}
                          {canUpdate && (
                            <button
                              type="button"
                              disabled={pending}
                              onClick={() => {
                                setEditing((id) => (id === v.id ? null : v.id));
                                setAdding(false);
                              }}
                              className="text-muted-foreground hover:text-foreground"
                              title="Edit"
                              aria-label={`Edit ${v.name}`}
                            >
                              <Pencil className="size-4" />
                            </button>
                          )}
                          {canDelete && (
                            <button
                              type="button"
                              disabled={pending}
                              onClick={() => remove(v)}
                              className="text-muted-foreground hover:text-destructive"
                              title="Remove"
                              aria-label={`Remove ${v.name}`}
                            >
                              <Trash2 className="size-4" />
                            </button>
                          )}
                        </div>
                      </td>
                    </tr>
                    {editing === v.id && canUpdate && (
                      <tr>
                        <td colSpan={6} className="pb-3">
                          <VendorForm
                            vendor={v}
                            locked={v.status === "approved" && !canApprove}
                            pending={pending}
                            onCancel={() => setEditing(null)}
                            onError={setError}
                            onSubmit={(fd) =>
                              run(
                                () => sendWithFiles(fd, (sent) => updateVendor(v.id, sent)),
                                () => setEditing(null)
                              )
                            }
                          />
                        </td>
                      </tr>
                    )}
                  </Fragment>
                ))}
              </tbody>
            </table>
          )}
        </CardContent>
      </Card>
    </div>
  );
}
