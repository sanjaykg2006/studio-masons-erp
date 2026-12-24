"use server";

import { revalidatePath } from "next/cache";

import { createAdminClient } from "@/core/supabase/admin";
import { createClient } from "@/core/supabase/server";
import { authorize } from "@/core/rbac/can";
import { hasUpload, takeUpload } from "@/core/uploads/server";
import { logAudit } from "@/modules/audit/log";
import type { VendorInput, VendorStatus } from "@/modules/procurement/types";
import {
  PAPER_KINDS,
  PAPER_LABEL,
  PAPER_TYPE_ERROR,
  paperType,
  type PaperKind,
  type PapersOf,
  type VendorPapers,
} from "@/modules/procurement/vendor-papers";

export type ActionResult = { ok: true } | { ok: false; error: string };
const ok: ActionResult = { ok: true };
const fail = (error: string): ActionResult => ({ ok: false, error });

const refresh = () => revalidatePath("/procurement");

/** Private bucket: PAN, GSTIN, bank proof, Aadhaar and MSME files. */
const DOCS_BUCKET = "vendor-docs";

/** Best effort: a file left behind is private and harmless. */
async function removeFiles(paths: string[]) {
  if (paths.length) await createAdminClient().storage.from(DOCS_BUCKET).remove(paths);
}

/**
 * Store the form's files, then save the vendor. The rules are save_vendor's
 * (0117); the form checks the same ones before it uploads anything.
 */
async function saveVendor(vendorId: string | null, formData: FormData): Promise<ActionResult> {
  let input: VendorInput;
  try {
    input = JSON.parse(String(formData.get("vendor"))) as VendorInput;
  } catch {
    return fail("Could not read the form. Try again.");
  }
  if (!input?.name?.trim()) return fail("Enter a vendor name.");

  const storage = createAdminClient().storage.from(DOCS_BUCKET);
  const files: Partial<Record<PaperKind, { path: string; name: string }>> = {};
  const stored: string[] = [];
  const undo = async (error: string) => {
    await removeFiles(stored);
    return fail(error);
  };

  for (const kind of PAPER_KINDS) {
    if (!hasUpload(formData, kind)) continue;
    const file = await takeUpload(formData, kind);
    if (!file) return undo(`The ${PAPER_LABEL[kind]} did not finish uploading. Choose it again.`);
    const contentType = paperType(file.name);
    if (!contentType) return undo(PAPER_TYPE_ERROR);
    const path = `${kind}/${crypto.randomUUID()}-${file.name.replace(/[^\w.\- ]+/g, "_")}`;
    const { error } = await storage.upload(path, file, { contentType });
    if (error) return undo(error.message);
    stored.push(path);
    files[kind] = { path, name: file.name };
  }

  const supabase = await createClient();
  const { data, error } = await supabase.rpc("save_vendor", {
    p_vendor: vendorId,
    p_input: input,
    p_files: files,
  });
  if (error) return undo(error.message);
  await removeFiles((data as { remove: string[] }).remove);

  const replaced = Object.keys(files);
  const withFiles = replaced.length ? ` (documents: ${replaced.join(", ")})` : "";
  await logAudit(
    vendorId ? "procurement.vendor.update" : "procurement.vendor.create",
    `${vendorId ? "Edited" : "Added"} vendor "${input.name.trim()}"${withFiles}`,
    { vendorId: (data as { id: string }).id }
  );
  refresh();
  return ok;
}

/** Add a vendor to the directory. Lands as "Pending" until it is approved. */
export async function createVendor(formData: FormData): Promise<ActionResult> {
  const denied = await authorize("procurement.vendor", "create");
  if (denied) return denied;
  return saveVendor(null, formData);
}

/** Edit a vendor's details, or replace its documents. */
export async function updateVendor(vendorId: string, formData: FormData): Promise<ActionResult> {
  const denied = await authorize("procurement.vendor", "update");
  if (denied) return denied;
  return saveVendor(vendorId, formData);
}

/** A vendor's bank details and which files it has, for people allowed to see them. */
export async function getVendorPapers(
  of: PapersOf,
  id: string
): Promise<{ ok: true; papers: VendorPapers } | { ok: false; error: string }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("vendor_papers", { p_kind: of, p_id: id });
  if (error) return { ok: false, error: error.message };
  return { ok: true, papers: data as VendorPapers };
}

/** A short-lived signed link to one of a vendor's documents. */
export async function getVendorFileUrl(
  vendorId: string,
  kind: PaperKind
): Promise<{ ok: true; url: string } | { ok: false; error: string }> {
  const supabase = await createClient();
  // RLS returns the row only to people who may see this vendor's documents.
  const { data: file } = await supabase
    .from("procurement_vendor_files")
    .select("storage_path")
    .eq("vendor_id", vendorId)
    .eq("kind", kind)
    .maybeSingle();
  if (!file) return { ok: false, error: "File not found." };
  const { data, error } = await createAdminClient()
    .storage.from(DOCS_BUCKET)
    .createSignedUrl(file.storage_path, 60);
  if (error || !data) return { ok: false, error: error?.message ?? "Could not create a link." };
  return { ok: true, url: data.signedUrl };
}

/** Set a vendor's legitimacy status — the Finance approval gate (approve verb). */
export async function setVendorStatus(vendorId: string, status: VendorStatus): Promise<ActionResult> {
  const denied = await authorize("procurement.vendor", "approve");
  if (denied) return denied;

  const supabase = await createClient();
  const { error } = await supabase.rpc("set_vendor_status", {
    p_vendor: vendorId,
    p_status: status,
  });
  if (error) return fail(error.message);
  await logAudit("procurement.vendor.status", `Set a vendor to "${status}"`, { vendorId, status });
  refresh();
  return ok;
}

/** Switch a vendor off (hidden from new POs, kept on record) or back on. */
export async function setVendorActive(vendorId: string, active: boolean): Promise<ActionResult> {
  const denied = await authorize("procurement.vendor", "approve");
  if (denied) return denied;

  const supabase = await createClient();
  const { error } = await supabase.rpc("set_vendor_active", { p_vendor: vendorId, p_active: active });
  if (error) return fail(error.message);
  await logAudit(
    "procurement.vendor.active",
    active ? "Set a vendor active" : "Set a vendor inactive",
    { vendorId }
  );
  refresh();
  return ok;
}

/**
 * Approve or reject the stage a new vendor is waiting on. Its stages are set on
 * Access Control → Approval flows; the last approval marks the vendor approved.
 */
export async function decideVendor(
  approvalId: string,
  approve: boolean,
  note: string
): Promise<ActionResult> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("approval_decide", {
    p_request: approvalId,
    p_approve: approve,
    p_note: note,
  });
  if (error) return fail(error.message);
  await logAudit(
    "procurement.vendor.status",
    approve ? "Approved a vendor stage" : "Rejected a vendor",
    { approvalId }
  );
  refresh();
  return ok;
}

/** Remove a vendor from the directory (delete verb). */
export async function deleteVendor(vendorId: string): Promise<ActionResult> {
  const denied = await authorize("procurement.vendor", "delete");
  if (denied) return denied;

  // Read as the server: whoever may delete a vendor may not be shown its files.
  const { data: files } = await createAdminClient()
    .from("procurement_vendor_files")
    .select("storage_path")
    .eq("vendor_id", vendorId);
  const supabase = await createClient();
  const { data: gone, error } = await supabase
    .from("procurement_vendors")
    .delete()
    .eq("id", vendorId)
    .select("id");
  if (error) return fail(error.message);
  if (gone.length) await removeFiles((files ?? []).map((f) => f.storage_path as string));
  await logAudit("procurement.vendor.delete", "Removed a vendor", { vendorId });
  refresh();
  return ok;
}
