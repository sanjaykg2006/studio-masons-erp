"use client";

import { useRouter } from "next/navigation";
import { Fragment, type FormEvent, useState, useTransition } from "react";
import { Check, Download, FileText, Plus, Trash2 } from "lucide-react";

import { sendWithFiles } from "@/core/uploads/client";
import { cn } from "@/lib/utils";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { ErrorNotice } from "@/components/ui/error-notice";
import {
  KIND_LABEL,
  PETTYCASH_STATUS_LABEL,
  inr,
  type PettyCashCategory,
  type PettyCashEntry,
  type PettyCashStatus,
  type ProjectOption,
} from "@/modules/pettycash/types";
import {
  createPettyCash,
  decidePettyCash,
  deletePettyCash,
  getVoucherUrl,
  payPettyCash,
  rejectPettyCash,
  savePettyCashCategory,
  setPettyCashCategoryActive,
} from "@/modules/pettycash/actions";
import { validatePettyCash } from "@/modules/pettycash/validation";
import { summarizePettyCash } from "@/modules/pettycash/analytics";
import { PettyCashSummaryPanel } from "@/modules/pettycash/components/pettycash-summary";

/** Personal expenses are everyone's; petty cash is filed by Directors. */
type Tab = "expenses" | "pettycash";
const tabOf = (e: PettyCashEntry): Tab => (e.kind === "expense" ? "expenses" : "pettycash");

type Result = { ok: true } | { ok: false; error: string };
const field = "border-input bg-background h-9 rounded-md border px-2 text-sm";

const STATUS_TONE: Record<PettyCashStatus, string> = {
  pending_billing: "bg-amber-500/15 text-amber-700 dark:text-amber-400",
  pending_md: "bg-purple-500/15 text-purple-700 dark:text-purple-400",
  pending_approval: "bg-amber-500/15 text-amber-700 dark:text-amber-400",
  pending_accounts: "bg-blue-500/15 text-blue-700 dark:text-blue-400",
  paid: "bg-emerald-500/15 text-emerald-700 dark:text-emerald-400",
  rejected: "bg-destructive/10 text-destructive",
};

export function PettyCashView({
  entries: all,
  categories,
  projects,
  canManageCategories,
  seesAll,
  canFilePettyCash,
  today,
}: {
  entries: PettyCashEntry[];
  categories: PettyCashCategory[];
  projects: ProjectOption[];
  canManageCategories: boolean;
  /** Sees everyone's entries (Billing / Accounts / MD), not just their own. */
  seesAll: boolean;
  /** Holds a job title that files petty cash. */
  canFilePettyCash: boolean;
  /** Today in India (YYYY-MM-DD), from the server. */
  today: string;
}) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [error, setError] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [managing, setManaging] = useState(false);

  // Petty cash shows only to people who file, approve, pay or oversee it.
  const showPettyCash = canFilePettyCash || seesAll || all.some((e) => tabOf(e) === "pettycash");
  const [chosen, setChosen] = useState<Tab>(canFilePettyCash ? "pettycash" : "expenses");
  const tab: Tab = showPettyCash ? chosen : "expenses";
  const entries = all.filter((e) => tabOf(e) === tab);
  const canAdd = tab === "expenses" || canFilePettyCash;

  const run = (fn: () => Promise<Result>, after?: () => void) =>
    startTransition(async () => {
      setError(null);
      const res = await fn();
      if (!res.ok) setError(res.error);
      else {
        after?.();
        router.refresh();
      }
    });

  const openVoucher = (id: string) =>
    startTransition(async () => {
      const res = await getVoucherUrl(id);
      if (res.ok) window.open(res.url, "_blank", "noopener,noreferrer");
      else setError(res.error);
    });

  const reject = (e: PettyCashEntry) => {
    const reason = prompt(`Reject this ${inr(e.amount)} entry — reason?`);
    if (reason === null) return;
    // At an approval stage the engine rejects it; at payment, Accounts does.
    run(() =>
      e.status === "pending_approval" && e.approval_id
        ? decidePettyCash(e.approval_id, false, reason)
        : rejectPettyCash(e.id, reason)
    );
  };

  const remove = (e: PettyCashEntry) => {
    if (!confirm("Remove this claim?")) return;
    run(() => deletePettyCash(e.id));
  };

  const exportMine = () => {
    const mine = entries.filter((e) => e.mine);
    const headers = [
      "Date", "Category", "Type", "Project", "Amount", "Status", "Description",
    ];
    const rows = mine.map((e) => [
      e.spent_on, e.category_name ?? "", KIND_LABEL[e.kind], e.project_name ?? "Company",
      e.amount, PETTYCASH_STATUS_LABEL[e.status], e.description ?? "",
    ]);
    const csv = [headers, ...rows]
      .map((r) => r.map((c) => `"${String(c).replace(/"/g, '""')}"`).join(","))
      .join("\n");
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([csv], { type: "text/csv" }));
    a.download = tab === "expenses" ? "my-personal-expenses.csv" : "my-petty-cash.csv";
    a.click();
  };

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h1 className="text-2xl font-semibold tracking-tight">
            {showPettyCash ? "Expenses & Petty Cash" : "Personal expenses"}
          </h1>
          <p className="text-muted-foreground">
            {tab === "expenses"
              ? "Paid for something for work? Claim it here with the bill. Once it is approved, Accounts pays you back."
              : "Petty cash is filed by Directors. Once it is approved, Accounts pays it."}
          </p>
        </div>
        <div className="flex items-center gap-2">
          <Button size="sm" variant="outline" onClick={exportMine}>
            <Download className="size-4" /> Export mine
          </Button>
          {canManageCategories && (
            <Button size="sm" variant="outline" onClick={() => setManaging((m) => !m)}>
              Categories
            </Button>
          )}
          {canAdd && (
            <Button size="sm" onClick={() => setAdding((a) => !a)}>
              <Plus className="size-4" /> {tab === "expenses" ? "Add expense" : "Add petty cash"}
            </Button>
          )}
        </div>
      </div>

      {showPettyCash && (
        <div className="flex flex-wrap gap-1 border-b">
          {(["expenses", "pettycash"] as const).map((t) => (
            <button
              key={t}
              type="button"
              aria-pressed={tab === t}
              onClick={() => {
                setChosen(t);
                setAdding(false);
                setError(null);
              }}
              className={cn(
                "-mb-px border-b-2 px-3 py-2 text-sm font-medium",
                tab === t
                  ? "border-foreground text-foreground"
                  : "text-muted-foreground hover:text-foreground border-transparent"
              )}
            >
              {t === "expenses" ? "Personal expenses" : "Petty cash"}{" "}
              <span className="text-muted-foreground text-xs">
                ({all.filter((e) => tabOf(e) === t).length})
              </span>
            </button>
          ))}
        </div>
      )}

      <ErrorNotice error={error} onDismiss={() => setError(null)} />

      {entries.length > 0 && (
        <PettyCashSummaryPanel
          summary={summarizePettyCash(entries, today)}
          title={
            tab === "expenses"
              ? seesAll ? "All personal expenses" : "Your personal expenses"
              : seesAll ? "All petty cash" : "Your petty cash"
          }
        />
      )}

      {managing && canManageCategories && (
        <CategoryManager categories={categories} pending={pending} run={run} />
      )}

      {adding && canAdd && (
        <LogForm
          key={tab}
          personal={tab === "expenses"}
          categories={categories.filter((c) => c.active)}
          projects={projects}
          today={today}
          pending={pending}
          onError={setError}
          onCancel={() => setAdding(false)}
          onDone={() => {
            setAdding(false);
            router.refresh();
          }}
        />
      )}

      <Card>
        <CardContent className="pt-6">
          {entries.length === 0 ? (
            <p className="text-muted-foreground text-sm">{tab === "expenses" ? "No personal expenses yet." : "No petty cash yet."}</p>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead>
                  <tr className="text-muted-foreground border-b text-left">
                    <th className="py-2 font-medium">Date</th>
                    <th className="py-2 font-medium">Who / Category</th>
                    <th className="py-2 font-medium">Project</th>
                    <th className="py-2 font-medium">Amount</th>
                    <th className="py-2 font-medium">Status</th>
                    <th className="py-2" />
                  </tr>
                </thead>
                <tbody>
                  {entries.map((e) => (
                    <Fragment key={e.id}>
                      <tr className="border-b last:border-0">
                        <td className="text-muted-foreground py-2">{e.spent_on}</td>
                        <td className="py-2">
                          <div className="font-medium">{e.category_name ?? "—"}</div>
                          <div className="text-muted-foreground text-xs">
                            {e.mine ? "You" : e.created_name ?? "—"}
                            {e.kind !== "expense" && ` · ${KIND_LABEL[e.kind]}`}
                          </div>
                          {e.description && <div className="max-w-72 text-xs break-words">{e.description}</div>}
                        </td>
                        <td className="text-muted-foreground py-2">{e.project_name ?? "Company"}</td>
                        <td className="py-2">{inr(e.amount)}</td>
                        <td className="py-2">
                          <span className={cn("rounded-full px-2 py-0.5 text-[10px] font-medium", STATUS_TONE[e.status])}>
                            {e.status === "pending_approval" && e.stage_label
                              ? `Awaiting ${e.stage_label}`
                              : PETTYCASH_STATUS_LABEL[e.status]}
                          </span>
                          {e.status === "rejected" && e.reject_reason && (
                            <div className="text-muted-foreground text-[10px]">{e.reject_reason}</div>
                          )}
                        </td>
                        <td className="py-2">
                          <div className="flex items-center justify-end gap-1">
                            {e.file_path && (
                              <button
                                type="button"
                                disabled={pending}
                                onClick={() => openVoucher(e.id)}
                                className="text-muted-foreground hover:text-foreground"
                                title="Open voucher"
                                aria-label="Open voucher"
                              >
                                <FileText className="size-4" />
                              </button>
                            )}
                            {e.status === "pending_approval" && e.can_approve && e.approval_id && (
                              <Button
                                size="sm"
                                disabled={pending}
                                onClick={() => run(() => decidePettyCash(e.approval_id!, true, ""))}
                                title={e.stage_label ?? undefined}
                              >
                                <Check className="size-4" /> Approve
                              </Button>
                            )}
                            {e.status === "pending_accounts" && e.can_pay && (
                              <Button size="sm" disabled={pending} onClick={() => run(() => payPettyCash(e.id))}>
                                Pay
                              </Button>
                            )}
                            {((e.status === "pending_approval" && e.can_approve) ||
                              (e.status === "pending_accounts" && e.can_reject)) && (
                              <Button size="sm" variant="outline" disabled={pending} onClick={() => reject(e)}>
                                Reject
                              </Button>
                            )}
                            {e.mine && e.status === "pending_approval" && (
                              <button
                                type="button"
                                disabled={pending}
                                onClick={() => remove(e)}
                                className="text-muted-foreground hover:text-destructive"
                                title="Remove"
                                aria-label="Remove entry"
                              >
                                <Trash2 className="size-4" />
                              </button>
                            )}
                          </div>
                        </td>
                      </tr>
                    </Fragment>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </CardContent>
      </Card>
    </div>
  );
}

function LogForm({
  personal,
  categories,
  projects,
  today,
  pending,
  onError,
  onCancel,
  onDone,
}: {
  /** A personal expense (bill compulsory), rather than petty cash. */
  personal: boolean;
  categories: PettyCashCategory[];
  projects: ProjectOption[];
  today: string;
  pending: boolean;
  onError: (e: string) => void;
  onCancel: () => void;
  onDone: () => void;
}) {
  const [amount, setAmount] = useState("");
  const [categoryId, setCategoryId] = useState("");
  const [kind, setKind] = useState(personal ? "expense" : "reimbursement");
  const [projectId, setProjectId] = useState("");
  const [spentOn, setSpentOn] = useState("");
  const [description, setDescription] = useState("");
  const [file, setFile] = useState<File | null>(null);
  const [submitting, startSubmit] = useTransition();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    const problem = validatePettyCash({ amount: parseFloat(amount || "0"), kind, hasFile: !!file });
    if (problem) return onError(problem);
    const fd = new FormData();
    fd.set("amount", amount);
    fd.set("category_id", categoryId);
    fd.set("kind", kind);
    fd.set("project_id", projectId);
    fd.set("spent_on", spentOn);
    fd.set("description", description);
    if (file) fd.set("file", file);
    startSubmit(async () => {
      const res = await sendWithFiles(fd, createPettyCash);
      if (!res.ok) onError(res.error);
      else onDone();
    });
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">{personal ? "New personal expense" : "New petty cash"}</CardTitle>
      </CardHeader>
      <CardContent>
        <form onSubmit={submit} className="space-y-2">
          <div className="flex flex-col gap-2 sm:flex-row">
            <Input inputMode="decimal" placeholder="Amount" value={amount} onChange={(e) => setAmount(e.target.value)} className="sm:w-32" aria-label="Amount" />
            <select className={cn(field, "sm:flex-1")} value={categoryId} onChange={(e) => setCategoryId(e.target.value)} aria-label="Category">
              <option value="">Category…</option>
              {categories.map((c) => (
                <option key={c.id} value={c.id}>{c.name}</option>
              ))}
            </select>
            {!personal && (
              <select className={cn(field, "sm:w-40")} value={kind} onChange={(e) => setKind(e.target.value)} aria-label="Type">
                <option value="reimbursement">Reimbursement</option>
                <option value="float">Cash float</option>
              </select>
            )}
          </div>
          <div className="flex flex-col gap-2 sm:flex-row">
            <select className={cn(field, "sm:flex-1")} value={projectId} onChange={(e) => setProjectId(e.target.value)} aria-label="Project">
              <option value="">Company (no project)</option>
              {projects.map((p) => (
                <option key={p.id} value={p.id}>{p.name}</option>
              ))}
            </select>
            <label className="text-muted-foreground flex items-center gap-2 text-xs">
              Spent on
              <input type="date" className={field} value={spentOn} max={today} onChange={(e) => setSpentOn(e.target.value)} aria-label="Date spent" />
            </label>
          </div>
          <Input placeholder="Description (optional)" value={description} onChange={(e) => setDescription(e.target.value)} aria-label="Description" />
          <div className="flex flex-wrap items-center gap-2">
            <label className="text-muted-foreground flex min-w-0 flex-wrap items-center gap-2 text-xs">
              {personal ? "Bill or receipt (required)" : "Voucher (optional)"}
              <input type="file" onChange={(e) => setFile(e.target.files?.[0] ?? null)} className="min-w-0" />
            </label>
            <Button type="submit" size="sm" disabled={pending || submitting}>Submit</Button>
            <Button type="button" size="sm" variant="outline" onClick={onCancel}>Cancel</Button>
          </div>
        </form>
      </CardContent>
    </Card>
  );
}

function CategoryManager({
  categories,
  pending,
  run,
}: {
  categories: PettyCashCategory[];
  pending: boolean;
  run: (fn: () => Promise<Result>, after?: () => void) => void;
}) {
  const [name, setName] = useState("");
  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">Expense and petty-cash categories</CardTitle>
      </CardHeader>
      <CardContent className="space-y-3">
        <form
          className="flex gap-2"
          onSubmit={(e) => {
            e.preventDefault();
            run(() => savePettyCashCategory(null, name), () => setName(""));
          }}
        >
          <Input placeholder="New category" value={name} onChange={(e) => setName(e.target.value)} className="max-w-xs" aria-label="New category" />
          <Button type="submit" size="sm" disabled={pending}>Add</Button>
        </form>
        <div className="space-y-1">
          {categories.map((c) => (
            <div key={c.id} className="flex items-center justify-between border-b py-1.5 text-sm last:border-0">
              <span className={c.active ? "" : "text-muted-foreground line-through"}>{c.name}</span>
              <Button size="sm" variant="outline" disabled={pending} onClick={() => run(() => setPettyCashCategoryActive(c.id, !c.active))}>
                {c.active ? "Deactivate" : "Activate"}
              </Button>
            </div>
          ))}
          {categories.length === 0 && <p className="text-muted-foreground text-sm">No categories yet.</p>}
        </div>
      </CardContent>
    </Card>
  );
}
