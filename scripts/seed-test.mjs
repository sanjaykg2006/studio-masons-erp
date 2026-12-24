// Reset the test ERP to its demo: fake people and fake work — never run against live.
//
// Clears everything people entered on the test ERP (projects, vendors, POs,
// money, tasks, files), then fills in one connected story: five projects from
// first brief to handover, with something waiting for each approver. The setup
// (roles, ticks, approval stages, templates) is left alone, and so is the
// Activity Log. Dates are counted from today, so it always looks current: run
// it again before showing the ERP to anyone.
//
// Run `npm run test-env:copy-setup` first if the live setup has changed (the
// roles and departments named here come from it).
//
// Usage:  npm run test-env:seed
// Needs in .env.local: TEST_SUPABASE_URL, TEST_SUPABASE_SERVICE_ROLE_KEY,
//                      TEST_USER_PASSWORD, and NEXT_PUBLIC_SUPABASE_URL (to
//                      make sure the target is not live).

import { createHash } from "node:crypto";

import { PDFDocument, StandardFonts, rgb } from "pdf-lib";
import { createClient } from "@supabase/supabase-js";

const need = (name) => {
  const v = process.env[name];
  if (!v) throw new Error(`Missing ${name} in .env.local`);
  return v;
};
const testUrl = need("TEST_SUPABASE_URL");
if (new URL(need("NEXT_PUBLIC_SUPABASE_URL")).host === new URL(testUrl).host) {
  throw new Error("TEST_SUPABASE_URL points at the live project — refusing to seed it.");
}
const password = need("TEST_USER_PASSWORD");
const db = createClient(testUrl, need("TEST_SUPABASE_SERVICE_ROLE_KEY"), {
  auth: { persistSession: false, autoRefreshToken: false },
});

const check = (what, { data, error }) => {
  if (error) throw new Error(`${what}: ${error.message}`);
  return data;
};
const upsert = async (table, rows, onConflict = "id") =>
  check(`Writing ${table}`, await db.from(table).upsert(rows, { onConflict }));

// Fixed ids: `id("project-a")` is the same uuid on every run.
const id = (name) => {
  const h = createHash("sha256").update(`studio-masons-test:${name}`).digest("hex");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-8${h.slice(17, 20)}-${h.slice(20, 32)}`;
};

// ── Lookups from the copied setup ───────────────────────────────────────────
const roles = check("Reading roles", await db.from("roles").select("id, label, department_id"));
const depts = check("Reading departments", await db.from("departments").select("id, key"));
const dept = (key) => {
  const d = depts.find((x) => x.key === key);
  if (!d) throw new Error(`No "${key}" department — run npm run test-env:copy-setup first`);
  return d.id;
};
const role = (label, deptKey = null) => {
  const r = roles.find(
    (x) => x.label === label && (deptKey ? x.department_id === dept(deptKey) : x.department_id === null)
  );
  if (!r) throw new Error(`No role "${label}"${deptKey ? ` in ${deptKey}` : ""} — run test-env:copy-setup`);
  return r.id;
};

// ── People ──────────────────────────────────────────────────────────────────
// key, name, job title, [department, all-projects role], lead of
const PEOPLE = [
  ["admin", "Nisha Varma", "Administrator"],
  ["md", "Raghav Menon", "Managing Director"],
  ["director", "Vikram Shetty", "Director", ["project_management", "Project Director"], "project_management"],
  ["cofounder", "Leela Thomas", "Co-Founder"],
  ["financehead", "Suresh Iyer", "Staff", ["finance", "Finance Head"], "finance"],
  ["accounts", "Divya Nair", "Staff", ["finance", "Accounts Team"]],
  ["buyer", "Karthik Reddy", "Staff", ["procurement", "Procurement Manager"], "procurement"],
  ["pm", "Anjali Desai", "Staff", ["project_management", null]],
  ["site", "Imran Sheikh", "Staff", ["project_management", null]],
  ["designer", "Meera Joshi", "Staff", ["design", "Designer"], "design"],
  ["staff", "Rohan Das", "Staff"],
];
const email = (key) => `${key}@example.com`;

const existing = check("Listing users", await db.auth.admin.listUsers({ perPage: 200 })).users;
const uid = {};
for (const [key, name] of PEOPLE) {
  const found = existing.find((u) => u.email === email(key));
  if (found) {
    check(`Updating ${key}`, await db.auth.admin.updateUserById(found.id, { password, email_confirm: true }));
    uid[key] = found.id;
  } else {
    const created = check(
      `Creating ${key}`,
      await db.auth.admin.createUser({ email: email(key), password, email_confirm: true, user_metadata: { full_name: name } })
    );
    uid[key] = created.user.id;
  }
}

await upsert(
  "profiles",
  PEOPLE.map(([key, name, title]) => ({ id: uid[key], email: email(key), full_name: name, role_id: role(title) }))
);
await upsert(
  "team_members",
  PEOPLE.filter((p) => p[3]).map(([key, , , [d, r]]) => ({
    department_id: dept(d),
    user_id: uid[key],
    all_projects: !!r,
    all_projects_role_id: r ? role(r, d) : null,
  })),
  "department_id,user_id"
);
await upsert(
  "department_leads",
  PEOPLE.filter((p) => p[4]).map(([key, , , , lead]) => ({ department_id: dept(lead), user_id: uid[key] })),
  "department_id,user_id"
);

// Paying petty cash is ticked per person, so the demo's Accounts person has it.
await upsert(
  "team_member_permissions",
  [{ department_id: dept("finance"), user_id: uid.accounts, resource: "pettycash.pay", action: "issue" }],
  "department_id,user_id,resource,action"
);

// ── Clear what people entered ───────────────────────────────────────────────
// Children before the rows they point at, where the database won't cascade.
const PEOPLE_DATA = [
  "approval_requests", "tasks", "pettycash_entries", "inventory_assets",
  "finance_invoices", "procurement_orders", "procurement_intents", "projects", "procurement_vendors",
];
for (const table of PEOPLE_DATA) {
  check(`Clearing ${table}`, await db.from(table).delete().not("id", "is", null));
}
const BUCKETS = ["design-files", "task-docs", "rfi-docs", "procurement-docs", "finance-docs", "pettycash-docs", "vendor-docs", "upload-staging"];
async function filesIn(bucket, folder = "") {
  const entries = check(`Listing ${bucket}`, await db.storage.from(bucket).list(folder, { limit: 1000 }));
  const paths = [];
  for (const e of entries) {
    const path = folder ? `${folder}/${e.name}` : e.name;
    if (e.id) paths.push(path);
    else paths.push(...(await filesIn(bucket, path)));
  }
  return paths;
}
for (const bucket of BUCKETS) {
  const paths = await filesIn(bucket);
  if (paths.length) check(`Emptying ${bucket}`, await db.storage.from(bucket).remove(paths));
}

// ── Dates (India time), counted from today ──────────────────────────────────
const todayIst = new Date(Date.now() + 5.5 * 3600_000).toISOString().slice(0, 10);
const day = (offset) => new Date(Date.parse(`${todayIst}T00:00:00Z`) + offset * 86_400_000).toISOString().slice(0, 10);
const at = (offset, time = "11:00") => new Date(`${day(offset)}T${time}:00+05:30`).toISOString();
/** Up to n days ago, but still this month — for the "paid this month" totals. */
const thisMonth = (n) => -Math.min(n, Number(todayIst.slice(8, 10)) - 1);

// ── Sample documents ────────────────────────────────────────────────────────
async function pdf(title, lines, plan = false) {
  const doc = await PDFDocument.create();
  const page = doc.addPage([595, 842]);
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const grey = rgb(0.45, 0.45, 0.45);
  page.drawText("SAMPLE - test ERP, not a real document", { x: 50, y: 795, size: 9, font, color: grey });
  page.drawText(title, { x: 50, y: 760, size: 18, font: bold });
  lines.forEach((l, i) => page.drawText(l, { x: 50, y: 730 - i * 18, size: 11, font }));
  if (plan) {
    const rooms = [["Living", 50, 330, 230, 220], ["Kitchen", 280, 430, 150, 120], ["Dining", 280, 330, 150, 100],
                   ["Bedroom 1", 50, 170, 190, 160], ["Bath", 240, 170, 90, 160], ["Bedroom 2", 330, 170, 200, 160],
                   ["Utility", 430, 330, 100, 220]];
    for (const [name, x, y, width, height] of rooms) {
      page.drawRectangle({ x, y, width, height, borderWidth: 2, borderColor: rgb(0.1, 0.1, 0.1) });
      page.drawText(name, { x: x + 10, y: y + height / 2, size: 11, font });
    }
  }
  return Buffer.from(await doc.save());
}
/** Stores a document and returns where it went. */
async function store(bucket, path, title, lines = [], plan = false) {
  const bytes = await pdf(title, lines, plan);
  check(`Storing ${path}`, await db.storage.from(bucket).upload(path, bytes, { contentType: "application/pdf", upsert: true }));
  return { path, size: bytes.length };
}

// ── Projects ────────────────────────────────────────────────────────────────
const pmDept = dept("project_management");
const [A, B, C, D, E] = ["a", "b", "c", "d", "e"].map((k) => id(`project-${k}`));
const project = (pid, code, name, client, location, status, phase, started, frozen) => ({
  id: pid, code, name, client, location, status, phase, department_id: pmDept, created_by: uid.director, created_at: at(started),
  frozen_at: frozen == null ? null : at(frozen), frozen_by: frozen == null ? null : uid.designer,
  finalised_at: status === "finalised" ? at(frozen) : null,
});
await upsert("projects", [
  project(A, "SM-101", "Green Meadows Villa", "Mr. R. Krishnan", "Whitefield, Bengaluru", "brief_approved", "execution", -120, -60),
  project(B, "SM-102", "Lakeside Office Fit-out", "Lakeside Tech Pvt Ltd", "Bellandur, Bengaluru", "brief_approved", "execution", -95, -45),
  project(C, "SM-104", "Orchid Dental Clinic", "Dr. Priya Kulkarni", "Jayanagar, Bengaluru", "brief_in_progress", "concept", -14),
  project(D, "SM-103", "Skyline Café", "Skyline Hospitality LLP", "Koramangala, Bengaluru", "brief_approved", "concept", -40),
  project(E, "SM-098", "Heritage Row Boutique", "Aarna Textiles", "Commercial Street, Bengaluru", "finalised", "execution", -300, -230),
]);
const PM = role("Project Manager", "project_management");
const SITE = role("SITE ENGINEER", "project_management");
await upsert(
  "project_members",
  [
    ...[A, B, C, D, E].map((project_id) => ({ project_id, user_id: uid.pm, role_id: PM })),
    ...[A, B].map((project_id) => ({ project_id, user_id: uid.site, role_id: SITE })),
  ],
  "project_id,user_id"
);

// Checklist: how many steps are ticked in each stage, in stage order.
const STAGES = ["brief_concept", "client_review", "design_freeze", "gfc_release", "site_execution"];
const DONE = { [A]: [3, 3, 2, 2, 1], [B]: [3, 3, 2, 1, 0], [C]: [1, 0, 0, 0, 0], [D]: [3, 2, 0, 0, 0], [E]: [9, 9, 9, 9, 9] };
const steps = check("Reading checklists", await db.from("project_steps").select("*").order("sort"));
await upsert("project_steps", steps.map((s) => {
  const inStage = steps.filter((x) => x.project_id === s.project_id && x.stage === s.stage);
  const done = inStage.findIndex((x) => x.id === s.id) < (DONE[s.project_id]?.[STAGES.indexOf(s.stage)] ?? 0);
  return { ...s, done, done_by: done ? uid.pm : null, done_at: done ? at(-10) : null };
}));

// ── Design briefs, answered from the live questionnaire ─────────────────────
// project → [words in the question, Yes/No, answer]
const ANSWERS = {
  [A]: [["total area available", "Yes", "3,800 sq ft over two floors"], ["new office, expansion", "", "New independent house"],
        ["timeline and handover", "", "Nine months, handover before the monsoon"]],
  [B]: [["total area available", "Yes", "4,200 sq ft carpet area on one floor"], ["new office, expansion", "", "New space, bare shell from the landlord"],
        ["headcount on day one", "", "42 people"], ["future headcount", "", "60 within two years"],
        ["timeline and handover", "", "14 weeks from design freeze"], ["premium client-facing", "Yes", "Premium at the front, functional at the back"],
        ["total workstations", "", "48"], ["manager cabins", "Yes", "Three cabins, the rest in open seating"],
        ["how many meeting rooms", "", "Two: one for 10 people, one for 6"], ["vc-enabled", "Yes", "Both meeting rooms"],
        ["reception required", "Yes", "Manned desk with a waiting area for six"], ["pantry required", "Yes", "Dry pantry with seating for 16"],
        ["cctv", "Yes", "Entry, reception and store"], ["acoustically treated", "Yes", "Fabric panels in the meeting rooms"]],
  [C]: [["total area available", "Yes", "1,650 sq ft, ground floor"], ["new office, expansion", "", "Moving from a smaller clinic nearby"],
        ["headcount on day one", "", "Two dentists and four staff"], ["future headcount", "", "A third dentist next year"],
        ["timeline and handover", "", "Ten weeks, opening in spring"], ["premium client-facing", "Yes", "Calm and bright, not hospital-like"],
        ["reception required", "Yes", "Front desk with a waiting area for eight"], ["pantry required", "Yes", "Small staff pantry"],
        ["cctv", "Yes", "Entry and waiting area only"], ["as-built drawings", "Yes", "Shared by the landlord"]],
  [D]: [["total area available", "Yes", "1,200 sq ft plus a terrace"], ["new office, expansion", "", "Renovation of an existing café"],
        ["timeline and handover", "", "Eight weeks, closed during the work"], ["cctv", "Yes", "Counter and entry"]],
  [E]: [["total area available", "Yes", "900 sq ft"], ["new office, expansion", "", "New store"], ["timeline and handover", "", "Twelve weeks"]],
};
const interior = check("Reading templates", await db.from("design_templates").select("id, design_template_versions(id, status)")
  .eq("discipline", "interior").eq("is_active", true))
  .map((t) => ({ template: t.id, version: t.design_template_versions.find((v) => v.status === "published")?.id }))
  .find((t) => t.version);
if (interior) {
  const brief = (key, project_id, status, created, approved) => ({
    id: id(`brief-${key}`), project_id, template_id: interior.template, template_version_id: interior.version, discipline: "interior",
    status, created_by: uid.designer, created_at: at(created),
    approved_by: approved == null ? null : uid.director, approved_at: approved == null ? null : at(approved),
  });
  const briefs = [brief("a", A, "approved", -115, -100), brief("b", B, "approved", -90, -78), brief("c", C, "in_review", -12),
                  brief("d", D, "approved", -38, -30), brief("e", E, "approved", -290, -280)];
  await upsert("project_briefs", briefs);
  const questions = check("Reading questions", await db.from("design_template_questions")
    .select("id, text, design_template_sections!inner(version_id)").eq("design_template_sections.version_id", interior.version));
  const rows = briefs.flatMap((b) => ANSWERS[b.project_id].flatMap(([find, yes_no, response]) => {
    const q = questions.find((x) => x.text.toLowerCase().includes(find));
    return q ? [{ brief_id: b.id, question_id: q.id, values: { ...(yes_no && { yes_no }), response } }] : [];
  }));
  await upsert("project_brief_answers", rows, "brief_id,question_id");
}

// ── Project files ───────────────────────────────────────────────────────────
const FILES = [
  [A, "site_information", "Site measurement report.pdf", uid.site, -112],
  [A, "client_submissions", "Client presentation - concept 2.pdf", uid.designer, -85],
  [A, "approved_design", "Approved layout - ground floor.pdf", uid.designer, -61, true],
  [A, "gfc_issued", "GFC-A-101 Ground floor plan R1.pdf", uid.designer, -52, true],
  [A, "gfc_issued", "GFC-E-201 Electrical layout R0.pdf", uid.designer, -50, true],
  [A, "boq_specs", "BOQ and specifications R2.pdf", uid.buyer, -55],
  [A, "site_records", "Weekly site report - week 6.pdf", uid.site, -3],
  [B, "working_drawings", "Partition layout R3.pdf", uid.designer, -48, true],
  [B, "gfc_issued", "GFC-A-110 Partition plan R0.pdf", uid.designer, -40, true],
  [B, "mep_coordination", "HVAC coordination notes.pdf", uid.designer, -42],
  [C, "site_information", "Site photos and measurements.pdf", uid.pm, -11],
  [D, "working_drawings", "Counter and seating options.pdf", uid.designer, -18, true],
  [D, "client_submissions", "Moodboard and materials.pdf", uid.designer, -9],
  [E, "archive", "Handover certificate.pdf", uid.pm, -95],
];
const projectFiles = [];
for (const [project_id, folder_key, name, uploaded_by, when, plan] of FILES) {
  const fid = id(`file-${project_id}-${name}`);
  const f = await store("design-files", `${project_id}/${folder_key}/${fid}-${name}`, name.replace(".pdf", ""), [`Dated ${day(when)}`], plan);
  projectFiles.push({ id: fid, project_id, folder_key, name, storage_path: f.path, mime_type: "application/pdf",
    size_bytes: f.size, uploaded_by, created_at: at(when) });
}
await upsert("project_files", projectFiles);

// ── Vendors ─────────────────────────────────────────────────────────────────
let phone = 0;
const vendor = (key, name, type, trade, contact, extra = {}) => ({
  id: id(`vendor-${key}`), name, type, trade, status: "approved", active: true, contact_name: contact,
  contact_phone: `+91 90000 ${String(10001 + phone++).padStart(5, "0")}`, contact_email: `${key}@vendor.example.com`,
  address: "Peenya Industrial Area, Bengaluru", gst: "29ABCDE1234F1Z5", pan: "ABCDE1234F", ownership: "company",
  created_by: uid.buyer, created_at: at(-110), approved_by: uid.director, approved_at: at(-108), ...extra,
});
const waiting = { approved_by: null, approved_at: null };
const vendors = [
  vendor("balaji", "Sri Balaji Cement Traders", "supplier", "Cement & aggregates", "Mr. Balaji"),
  vendor("kaveri", "Kaveri Steel & Hardware", "supplier", "Steel", "Ms. Kavitha"),
  vendor("nirmal", "Nirmal Electricals", "subcontractor", "Electrical", "Mr. Nirmal"),
  vendor("tiles", "Marble Arch Tiles", "supplier", "Tiles & stone", "Mr. Farhan", { gst: "33ABCDE1234F1Z5", address: "Ambattur Industrial Estate, Chennai" }), // another state: IGST
  vendor("ply", "Greenwood Ply & Laminates", "supplier", "Plywood & laminates", "Ms. Sunita"),
  vendor("gypsum", "Decor Ceilings & Partitions", "subcontractor", "False ceiling & partitions", "Mr. Prakash"),
  vendor("cooling", "CoolBreeze HVAC", "subcontractor", "Air conditioning", "Mr. Joseph"),
  vendor("oldtimer", "Old Timer Supplies", "supplier", "General", "Sales desk", { active: false }),
  vendor("glass", "Deccan Glass & Glazing", "supplier", "Glass", "Ms. Rekha", { ...waiting, status: "draft", created_at: at(-2) }),
  vendor("quick", "QuickFix Contractors", "subcontractor", "General", "Mr. Dinesh", { ...waiting, status: "rejected", gst: null, created_at: at(-20) }),
];
for (const v of vendors) if (v.name.startsWith("Sri Balaji") || v.name.startsWith("Deccan")) v.ownership = "proprietorship";
await upsert("procurement_vendors", vendors);

// Their papers. QuickFix never sent any, which is why it was turned down.
for (const [i, v] of vendors.filter((x) => x.gst).entries()) {
  const owner = v.ownership === "proprietorship";
  const msme = i % 2 === 0 ? `UDYAM-KR-03-${String(12345 + i).padStart(7, "0")}` : null;
  const account = String(50100000000000 + i * 1111);
  await upsert("procurement_vendor_private", [{
    vendor_id: v.id, aadhaar_last4: owner ? String(4321 + i) : null, no_msme: !msme, msme_number: msme,
    bank_holder: v.name, bank_name: "Sample Bank, Bengaluru", bank_account_no: account, bank_ifsc: "SMPL0001234", updated_by: v.created_by,
  }], "vendor_id");
  const papers = [["pan", "PAN card", `PAN ${v.pan}`], ["gst", "GSTIN certificate", `GSTIN ${v.gst}`], ["bank", "Cancelled cheque", `Account ${account}`]];
  if (owner) papers.push(["aadhaar", "Aadhaar (masked)", `XXXX XXXX ${4321 + i}`]);
  if (msme) papers.push(["msme", "MSME certificate", msme]);
  const files = [];
  for (const [kind, title, line] of papers) {
    const f = await store("vendor-docs", `${kind}/${v.id}.pdf`, title, [v.name, line]);
    files.push({ vendor_id: v.id, kind, name: `${title}.pdf`, storage_path: f.path, uploaded_by: v.created_by });
  }
  await upsert("procurement_vendor_files", files, "vendor_id,kind");
}

// ── Budgets ─────────────────────────────────────────────────────────────────
// project → package → [key, description, unit, qty, rate]
const LINES = {
  A: {
    Civil: [["cement", "OPC 53 grade cement", "bag", 500, 380], ["sand", "River sand", "cum", 40, 2200],
            ["steel", "TMT steel 12 mm", "MT", 8, 64000]],
    Electrical: [["wire", "Copper wire 2.5 sq mm", "coil", 60, 1850], ["mcb", "MCB 32A double pole", "nos", 40, 420],
                 ["light", "LED downlight 12 W", "nos", 85, 640]],
    Finishes: [["tile", "Vitrified floor tile 800 x 800", "sqm", 260, 1150], ["paint", "Interior emulsion, two coats", "sqm", 900, 145],
               ["ply", "BWP plywood 19 mm", "sheet", 70, 2900]],
  },
  B: {
    Partitions: [["gypsum", "Gypsum board partition 100 mm", "sqm", 320, 980], ["glass", "Glass partition 12 mm toughened", "sqm", 75, 4200]],
    Interiors: [["ceiling", "Acoustic false ceiling", "sqm", 390, 1350], ["ply", "Laminated workstation 1500 mm", "nos", 48, 14500]],
    HVAC: [["ac", "Ductable AC unit 8.5 TR", "nos", 4, 185000]],
  },
  E: { Interiors: [["rack", "Display racks, powder coated", "nos", 24, 9500], ["counter", "Billing counter with storage", "nos", 2, 48000]] },
};
const PID = { A, B, E };
const line = (p, key, v = 1) => id(`line-${p}-${key}${v > 1 ? `-v${v}` : ""}`);
async function budget(p, version, { factor = 1, ...row }) {
  const bid = id(`budget-${p}${version > 1 ? `-v${version}` : ""}`);
  await upsert("procurement_budgets", [{ id: bid, project_id: PID[p], version_no: version, created_by: uid.pm, ...row }]);
  const packages = Object.entries(LINES[p]);
  await upsert("procurement_budget_packages", packages.map(([name], sort) => ({ id: id(`pkg-${p}-${name}-v${version}`), budget_id: bid, name, sort })));
  await upsert("procurement_budget_lines", packages.flatMap(([name, items]) => items.map(([key, description, unit, qty, rate], sort) => ({
    id: line(p, key, version), package_id: id(`pkg-${p}-${name}-v${version}`), description, unit, qty: Math.round(qty * factor), rate, sort }))));
}
await budget("A", 1, { status: "released", approved_by: uid.director, released_at: at(-56), created_at: at(-60) });
await budget("B", 1, { status: "released", approved_by: uid.director, released_at: at(-42), created_at: at(-46) });
await budget("B", 2, { status: "draft", factor: 1.1, submitted_at: at(-1), created_at: at(-3), notes: "10% more seating after the client added a team" });
await budget("E", 1, { status: "released", approved_by: uid.director, released_at: at(-225), created_at: at(-228) });

// ── Purchase intents ────────────────────────────────────────────────────────
const intent = (key, project_id, status, raised, notes, needed) => ({
  id: id(`intent-${key}`), project_id, status, raised_by: uid.pm, notes, needed_by: day(needed), created_at: at(raised),
  approved_by: status === "approved" ? uid.director : null, approved_at: status === "approved" ? at(raised + 1) : null,
});
await upsert("procurement_intents", [
  intent("a1", A, "approved", -50, "Slab casting, block A", -35),
  intent("a2", A, "approved", -32, "First-fix electrical", -20),
  intent("a3", A, "approved", -9, "Ground floor flooring", 10),
  intent("a4", A, "pending", -1, "Wardrobes, first floor", 21),
  intent("a5", A, "approved", -16, "Ceiling lights, both floors", 5),
  intent("b4", B, "approved", -22, "Glass partitions, meeting rooms", 0),
  intent("b1", B, "approved", -38, "Partition walls, level 2", -25),
  intent("b2", B, "approved", -8, "Workstations, phase 1", 18),
  intent("b3", B, "rejected", -15, "AC units, all four", 5),
  intent("e1", E, "approved", -220, "Showroom fit-out", -190),
]);
const intentLine = (key, i, budget_line_id, qty_requested, location) => ({ id: id(`il-${key}`), intent_id: id(`intent-${i}`), budget_line_id, qty_requested, location });
await upsert("procurement_intent_lines", [
  intentLine("a1-cement", "a1", line("A", "cement"), 200, "Block A"),
  intentLine("a1-steel", "a1", line("A", "steel"), 3, "Block A"),
  intentLine("a1-sand", "a1", line("A", "sand"), 20, "Block A"),
  intentLine("a5-light", "a5", line("A", "light"), 85, "Both floors"),
  intentLine("b4-glass", "b4", line("B", "glass"), 60, "Level 2"),
  intentLine("a2-wire", "a2", line("A", "wire"), 40, "Ground floor"),
  intentLine("a2-mcb", "a2", line("A", "mcb"), 24, "Ground floor"),
  intentLine("a3-tile", "a3", line("A", "tile"), 140, "Ground floor"),
  intentLine("a4-ply", "a4", line("A", "ply"), 32, "First floor"),
  intentLine("b1-gypsum", "b1", line("B", "gypsum"), 180, "Level 2"),
  intentLine("b2-ply", "b2", line("B", "ply"), 24, "Level 2"),
  intentLine("b3-ac", "b3", line("B", "ac"), 4, "Terrace"),
  intentLine("e1-rack", "e1", line("E", "rack"), 24, "Showroom"),
  intentLine("e1-counter", "e1", line("E", "counter"), 2, "Showroom"),
]);

// ── Purchase orders ─────────────────────────────────────────────────────────
const branches = check("Reading billing branches", await db.from("billing_branches").select("id, name").eq("active", true));
const branch = (branches.find((b) => b.name.startsWith("Karnataka")) ?? branches[0])?.id ?? null;
const money = (n) => Math.round(n * 100) / 100;
const orderTotal = {};
/** One PO with its lines; a released one also gets its signed PO and acceptance letter. */
async function order(key, { po, project_id, intent: i, vendor: v, status, raised, reviewed, approved, issued, lines, ...extra }) {
  const oid = id(`po-${key}`);
  orderTotal[key] = lines.reduce((sum, [, , , , qty, rate]) => sum + qty * rate, 0);
  const quote = await store("procurement-docs", `intent/${id(`intent-${i}`)}/support-${oid}.pdf`, `Quotation for ${po}`, lines.map(([, , d, u, q, r]) => `${d}: ${q} ${u} at Rs. ${r}`));
  const signed = issued == null ? null : await store("procurement-docs", `${oid}/po-signed.pdf`, `${po} (signed)`, [`Total Rs. ${orderTotal[key].toLocaleString("en-IN")}`]);
  const accepted = issued == null ? null : await store("procurement-docs", `${oid}/acceptance.pdf`, `Acceptance letter for ${po}`, ["We accept this purchase order and its terms."]);
  await upsert("procurement_orders", [{
    id: oid, project_id, intent_id: id(`intent-${i}`), vendor_id: id(`vendor-${v}`), po_number: po, status, billing_branch_id: branch,
    support_file: quote.path, po_file: signed?.path ?? null, acceptance_file: accepted?.path ?? null,
    prepared_by: uid.buyer, created_at: at(raised),
    finance_reviewed_by: reviewed == null ? null : uid.financehead, finance_reviewed_at: reviewed == null ? null : at(reviewed),
    director_approved_by: approved == null ? null : uid.director, director_approved_at: approved == null ? null : at(approved),
    issued_by: issued == null ? null : uid.buyer, issued_at: issued == null ? null : at(issued), ...extra,
  }]);
  await upsert("procurement_order_lines", lines.map(([lineKey, budgetLine, description, unit, qty_ordered, rate, budget_rate, location, gst_pct = 18], sort) => ({
    id: id(`ol-${lineKey}`), order_id: oid, budget_line_id: budgetLine, intent_line_id: id(`il-${lineKey}`), description, unit, qty_ordered, rate, gst_pct, budget_rate, location, sort })));
}
await order("a1", { po: "PO-002", project_id: A, intent: "a1", vendor: "balaji", status: "issued", raised: -47, reviewed: -46, approved: -45, issued: -44,
  lines: [["a1-cement", line("A", "cement"), "OPC 53 grade cement", "bag", 200, 370, 380, "Block A"]],
  advance_requested: 20000, advance_tds_pct: 0, advance_payable: 20000, advance_approved_by: uid.director, advance_approved_at: at(-42),
  advance_paid_by: uid.accounts, advance_paid_at: at(-41), advance_consumed: 14000 });
await order("a2", { po: "PO-009", project_id: A, intent: "a1", vendor: "kaveri", status: "draft", raised: -2,
  lines: [["a1-steel", line("A", "steel"), "TMT steel 12 mm", "MT", 3, 62500, 64000, "Block A"],
          ["a1-sand", line("A", "sand"), "River sand", "cum", 20, 2100, 2200, "Block A", 5]] });
await order("a3", { po: "PO-004", project_id: A, intent: "a2", vendor: "nirmal", status: "issued", raised: -29, reviewed: -28, approved: -28, issued: -27,
  lines: [["a2-wire", line("A", "wire"), "Copper wire 2.5 sq mm", "coil", 40, 1800, 1850, "Ground floor"],
          ["a2-mcb", line("A", "mcb"), "MCB 32A double pole", "nos", 24, 410, 420, "Ground floor"]] });
await order("a4", { po: "PO-008", project_id: A, intent: "a3", vendor: "tiles", status: "draft", raised: -5, reviewed: -3,
  lines: [["a3-tile", line("A", "tile"), "Vitrified floor tile 800 x 800", "sqm", 140, 1120, 1150, "Ground floor"]] });
await order("b1", { po: "PO-003", project_id: B, intent: "b1", vendor: "gypsum", status: "issued", raised: -35, reviewed: -34, approved: -33, issued: -32,
  lines: [["b1-gypsum", line("B", "gypsum"), "Gypsum board partition 100 mm", "sqm", 180, 960, 980, "Level 2"]],
  advance_requested: 30000, advance_tds_pct: 2, advance_payable: 29400 });
await order("b2", { po: "PO-007", project_id: B, intent: "b2", vendor: "ply", status: "draft", raised: -6, reviewed: -5, approved: -4,
  lines: [["b2-ply", line("B", "ply"), "Laminated workstation 1500 mm", "nos", 24, 14200, 14500, "Level 2"]] });
// Cancelled after release: it keeps its number, and the glass can be ordered again.
await order("b4", { po: "PO-005", project_id: B, intent: "b4", vendor: "gypsum", status: "cancelled", raised: -20, reviewed: -19, approved: -18, issued: -17,
  lines: [["b4-glass", line("B", "glass"), "Glass partition 12 mm toughened", "sqm", 60, 4100, 4200, "Level 2"]],
  cancel_reason: "Vendor cannot deliver before the handover date", cancel_requested_by: uid.buyer, cancel_requested_at: at(-14),
  cancelled_by: uid.director, cancelled_at: at(-13) });
// Released, then reopened yesterday for a better rate: its sign-offs start again.
await order("a5", { po: "PO-006", project_id: A, intent: "a5", vendor: "nirmal", status: "amending", raised: -14, issued: -11, version_no: 2,
  lines: [["a5-light", line("A", "light"), "LED downlight 12 W", "nos", 85, 595, 640, "Both floors"]] });
check("Saving the amendment", await db.from("procurement_order_amendments").insert({
  order_id: id("po-a5"), version_no: 1, note: "Vendor agreed to a lower rate for the full lot", created_by: uid.buyer, created_at: at(-1),
  lines_snapshot: [{ id: id("ol-a5-light"), description: "LED downlight 12 W", qty_ordered: 85, rate: 620, gst_pct: 18 }],
  prev_finance_reviewed_by: uid.financehead, prev_finance_reviewed_at: at(-13), prev_director_approved_by: uid.director, prev_director_approved_at: at(-12),
}));
await order("e1", { po: "PO-001", project_id: E, intent: "e1", vendor: "ply", status: "closed", raised: -215, reviewed: -214, approved: -213, issued: -212,
  lines: [["e1-rack", line("E", "rack"), "Display racks, powder coated", "nos", 24, 9200, 9500, "Showroom"],
          ["e1-counter", line("E", "counter"), "Billing counter with storage", "nos", 2, 46000, 48000, "Showroom"]] });

const remark = (key, order, when, body) => ({ id: id(`remark-${key}`), order_id: id(`po-${order}`), body, created_by: uid.buyer, created_at: at(when, "12:00") });
await upsert("procurement_order_remarks", [
  remark("a1", "a1", -26, "Balance 60 bags promised once block A footings are done."),
  remark("b1", "b1", -20, "First lot delivered. Vendor asked for a week more on the rest."),
  remark("b1b", "b1", -6, "Second lot in. 30 sqm still to come."),
  remark("b4", "b4", -14, "Asked two other glass vendors for quotes."),
  remark("a5", "a5", -1, "Rate down from 620 to 595 for the full lot."),
  remark("a4", "a4", -4, "Shade approved by the architect. Coming from Chennai, allow 5 days."),
]);

// The next PO raised carries on from here.
await upsert("procurement_po_counter", [{ only_row: true, last_number: 9 }], "only_row");

// ── Goods received ──────────────────────────────────────────────────────────
async function receipt(key, orderKey, when, notes, lines) {
  const rid = id(`receipt-${key}`);
  const oid = id(`po-${orderKey}`);
  await upsert("procurement_receipts", [{ id: rid, order_id: oid, received_on: day(when), notes, recorded_by: uid.buyer, created_at: at(when, "16:00") }]);
  await upsert("procurement_receipt_lines", lines.map(([l, qty_received]) => ({ id: id(`rl-${key}-${l}`), receipt_id: rid, order_line_id: id(`ol-${l}`), qty_received })));
  const grn = await store("procurement-docs", `${oid}/receipt-grn-${rid}.pdf`, "Goods received note", [`Received on ${day(when)}`, notes]);
  const challan = await store("procurement-docs", `${oid}/receipt-challan-${rid}.pdf`, "Delivery challan", [`Delivered on ${day(when)}`]);
  await upsert("procurement_receipt_files", [
    { id: id(`grn-${key}`), receipt_id: rid, kind: "grn", name: "GRN.pdf", storage_path: grn.path, uploaded_by: uid.buyer },
    { id: id(`challan-${key}`), receipt_id: rid, kind: "challan", name: "Challan.pdf", storage_path: challan.path, uploaded_by: uid.buyer },
  ]);
}
await receipt("a1", "a1", -40, "First truck, all bags dry", [["a1-cement", 80]]);
await receipt("a1b", "a1", -26, "Second truck", [["a1-cement", 60]]);
await receipt("a3", "a3", -22, "Checked against the delivery challan", [["a2-wire", 40], ["a2-mcb", 24]]);
await receipt("b1", "b1", -20, "Boards stacked on level 2", [["b1-gypsum", 120]]);
await receipt("b1b", "b1", -6, "Second lot", [["b1-gypsum", 30]]);
await receipt("e1", "e1", -195, "Complete, installed by the vendor", [["e1-rack", 24], ["e1-counter", 2]]);

// ── Material used on site ───────────────────────────────────────────────────
const used = (key, project_id, budget_line_id, qty, when, note) => ({ id: id(`use-${key}`), project_id, budget_line_id, qty, consumed_on: day(when), note, recorded_by: uid.site, created_at: at(when, "18:00") });
await upsert("inventory_consumption", [
  used("a1", A, line("A", "cement"), 65, -34, "Footings, block A"),
  used("a2", A, line("A", "cement"), 38, -17, "Plinth beams"),
  used("a3", A, line("A", "wire"), 14, -12, "Ground floor conduits"),
  used("b1", B, line("B", "gypsum"), 74, -10, "Meeting rooms"),
]);

// ── Company assets ──────────────────────────────────────────────────────────
const asset = (n, name, category, status, current_project_id, custodian, notes = null) => ({ id: id(`asset-${n}`), tag: `SM-A${String(n).padStart(3, "0")}`, name, category, status,
  current_project_id, custodian_id: custodian ? uid[custodian] : null, notes, created_by: uid.buyer, created_at: at(-100) });
await upsert("inventory_assets", [
  asset(1, "Laser level, 3-line", "Power tool", "in_use", A, "site"),
  asset(2, "Rotary hammer drill", "Power tool", "in_use", A, "site"),
  asset(3, "Tile cutter, 1200 mm", "Power tool", "in_use", B, "site"),
  asset(4, "Aluminium scaffolding set", "Site equipment", "in_use", B, "pm"),
  asset(5, "Total station", "Site equipment", "idle", null, "buyer", "Calibrated last month"),
  asset(6, "Site laptop", "Laptop", "in_use", A, "site"),
  asset(7, "Concrete vibrator", "Site equipment", "retired", null, null, "Motor burnt out"),
]);
await upsert("inventory_asset_transfers", [{ id: id("transfer-1"), asset_id: id("asset-5"), to_project_id: A, to_custodian_id: uid.site, status: "pending",
  note: "Needed for the first-floor setting out", requested_by: uid.buyer, requested_at: at(-1) }]);

// ── Finance ─────────────────────────────────────────────────────────────────
// Booked amounts follow accounts_approve_invoice: TDS on the work value,
// retention 5% of it, GST on top.
const invoices = {};
async function invoice(key, { project_id, order: o, vendor: v, no, theirs, billed, status, base, tds = 0, advance = 0, retention = false, booked, remarks = null }) {
  const iid = id(`invoice-${key}`);
  const gst = money(base * 0.18);
  const total = money(base + gst);
  const tdsAmount = status === "approved" ? money((base * tds) / 100) : 0;
  const held = status === "approved" && retention ? money(base * 0.05) : 0;
  const payable = money(total - tdsAmount - held - advance);
  const file = await store("finance-docs", `invoice/${iid}.pdf`, `Tax invoice ${theirs}`, [`Work value Rs. ${base.toLocaleString("en-IN")}`, `GST 18% Rs. ${gst.toLocaleString("en-IN")}`, `Total Rs. ${total.toLocaleString("en-IN")}`]);
  invoices[key] = { id: iid, project_id, total, payable, held };
  await upsert("finance_invoices", [{
    id: iid, project_id, order_id: id(`po-${o}`), vendor_id: id(`vendor-${v}`), invoice_no: no, vendor_invoice_no: theirs, vendor_invoice_date: day(billed), due_date: day(billed + 30),
    status, base_value: base, gst_amount: gst, amount_total: total, tds_pct: status === "approved" ? tds : null, tds_amount: tdsAmount, advance_deducted: advance,
    retention_held: held > 0, retention_amount: held, amount_payable: payable, file_path: file.path, remarks, created_by: uid.pm, created_at: at(billed + 1),
    ...(["approved", "pending_accounts"].includes(status) && { director_approved_by: uid.director, director_approved_at: at(billed + 2) }),
    ...(status === "approved" && { accounts_approved_by: uid.accounts, accounts_approved_at: at(booked) }),
  }]);
  await upsert("finance_invoice_lines", [{ id: id(`invoice-line-${key}`), invoice_id: iid, base, sgst: 9, cgst: 9, igst: 0, sort: 0 }]);
}
await invoice("a1", { project_id: A, order: "a1", vendor: "balaji", no: "SM-INV-0001", theirs: "SBC/2214", billed: -25, status: "approved", base: 51800, tds: 0.1, advance: 14000, retention: true, booked: -21 });
await invoice("a2", { project_id: A, order: "a3", vendor: "nirmal", no: "SM-INV-0002", theirs: "NE-0871", billed: -12, status: "approved", base: 48000, tds: 2, retention: true, booked: -8 });
await invoice("a3", { project_id: A, order: "a3", vendor: "nirmal", no: "SM-INV-0003", theirs: "NE-0902", billed: -3, status: "pending_director", base: 33840, remarks: "Balance against PO-004" });
await invoice("b1", { project_id: B, order: "b1", vendor: "gypsum", no: "SM-INV-0001", theirs: "DCP-118", billed: -16, status: "approved", base: 115200, tds: 2, retention: true, booked: -11 });
await invoice("b2", { project_id: B, order: "b1", vendor: "gypsum", no: "SM-INV-0002", theirs: "DCP-131", billed: -4, status: "pending_accounts", base: 28800 });
await invoice("b3", { project_id: B, order: "b1", vendor: "gypsum", no: "SM-INV-0003", theirs: "DCP-127", billed: -9, status: "rejected", base: 57600 });
await invoice("e1", { project_id: E, order: "e1", vendor: "ply", no: "SM-INV-0001", theirs: "GPL/560", billed: -190, status: "approved", base: 312800, tds: 2, retention: true, booked: -185 });

const payment = (key, inv, amount, priority, status, raised, { approved, paid, notes = null } = {}) => ({
  id: id(`payment-${key}`), project_id: invoices[inv].project_id, invoice_id: invoices[inv].id, amount, priority, status, notes, created_by: uid.pm, created_at: at(raised),
  director_approved_by: approved == null ? null : uid.director, director_approved_at: approved == null ? null : at(approved),
  paid_by: paid == null ? null : uid.accounts, paid_at: paid == null ? null : at(paid, "15:00"),
});
const payments = [
  payment("a1", "a1", invoices.a1.payable, "medium", "paid", -20, { approved: -19, paid: thisMonth(6) }),
  payment("a2", "a2", 30000, "medium", "approved", -6, { approved: -4, notes: "Part payment, balance next month" }),
  payment("b1", "b1", 80000, "high", "pending_director", -2, { notes: "Vendor needs it before the next delivery" }),
  payment("e1", "e1", invoices.e1.payable, "medium", "paid", -180, { approved: -179, paid: -178 }),
];
await upsert("finance_payment_requests", payments);
for (const p of payments.filter((x) => x.status !== "rejected")) {
  check("Totalling payment requests", await db.from("finance_invoices").update({ requested_amount: p.amount }).eq("id", p.invoice_id));
}
const retention = (key, due, extra = {}) => ({ id: id(`retention-${key}`), project_id: invoices[key].project_id, invoice_id: invoices[key].id, amount: invoices[key].held,
  due_date: day(due), status: "held", created_at: at(due - 365), ...extra });
await upsert("finance_retention", [retention("a1", 344), retention("a2", 357), retention("b1", 354)]);
await upsert("finance_retention", [retention("e1", 180, { early_requested_by: uid.director, early_requested_at: at(-2) })]);

// ── Petty cash ──────────────────────────────────────────────────────────────
const categories = check("Reading petty-cash categories", await db.from("pettycash_categories").select("id, name"));
const category = (name) => (categories.find((c) => c.name === name) ?? categories[0])?.id ?? null;
const CLAIMS = [
  // key, who, category, amount, for, spent on, status, project, paid on, reason
  ["taxi", "site", "Travel", 640, "Auto to Whitefield site with samples", -1, "pending_approval", A],
  ["lunch", "pm", "Food", 1850, "Working lunch with the client's team", -2, "pending_approval", B],
  ["print", "designer", "Misc", 780, "A1 prints of the partition plan", -5, "pending_accounts", B],
  ["courier", "buyer", "Misc", 320, "Courier of signed POs", thisMonth(9), "paid", null, thisMonth(5)],
  ["fuel", "site", "Travel", 1200, "Fuel, site visits this week", thisMonth(12), "paid", A, thisMonth(8)],
  ["snacks", "staff", "Food", 450, "Tea and snacks, team review", -34, "paid", null, -30],
  ["personal", "staff", "Misc", 2100, "Phone cover and charger", -8, "rejected", null],
  ["pooja", "director", "Misc", 1500, "Site pooja at Green Meadows", -3, "pending_approval", A],
];
await upsert("pettycash_entries", await Promise.all(CLAIMS.map(async ([key, who, cat, amount, description, spent, status, project_id, paid]) => {
  const file = await store("pettycash-docs", `voucher/${id(`voucher-${key}`)}.pdf`, "Cash voucher", [description, `Rs. ${amount}`, day(spent)]);
  return { id: id(`petty-${key}`), created_by: uid[who], project_id, category_id: category(cat), kind: who === "director" ? "reimbursement" : "expense", amount, description, spent_on: day(spent),
    file_path: file.path, status, created_at: at(spent, "19:00"),
    paid_by: paid == null ? null : uid.accounts, paid_at: paid == null ? null : at(paid, "15:30"),
    rejected_by: status === "rejected" ? uid.cofounder : null, rejected_at: status === "rejected" ? at(spent + 1) : null,
    reject_reason: status === "rejected" ? "For your own use, not a project or office cost" : null };
})));

// ── Change orders ───────────────────────────────────────────────────────────
const change = (key, project_id, title, reason, raised, status, note = null) => ({ id: id(`change-${key}`), project_id, title, reason, status, raised_by: uid.pm, raised_at: at(raised),
  decided_by: status === "open" ? null : uid.designer, decided_at: status === "open" ? null : at(raised + 2), decision_note: note });
await upsert("project_change_requests", [
  change("a1", A, "Move the utility door to the east wall", "The client wants direct access to the garden", -2, "open"),
  change("a2", A, "Add a skylight over the staircase", "More daylight on the landing", -48, "approved", "Fine structurally, drawing R1 updated"),
  change("b1", B, "Swap carpet tiles for vinyl in the open office", "Easier to clean", -21, "rejected", "Would fail the acoustic target in the brief"),
]);

// ── Questions between departments ───────────────────────────────────────────
const design = dept("design");
const DESIGNER = role("Designer", "design");
const rfi = (key, project_id, subject, status, raised, raiser) => ({ id: id(`rfi-${key}`), project_id, from_department_id: pmDept, to_department_id: design, subject, status,
  current_role_id: DESIGNER, raised_by: uid[raiser], created_at: at(raised), answered_at: status === "open" ? null : at(raised + 1), closed_at: status === "closed" ? at(raised + 2) : null });
await upsert("rfis", [
  rfi("a1", A, "Switch height in the kitchen", "open", -1, "site"),
  rfi("a2", A, "Tile joint direction in the living room", "answered", -7, "site"),
  rfi("b1", B, "False ceiling height in the meeting rooms", "closed", -24, "pm"),
]);
const said = (key, r, who, body, when, is_answer = false) => ({ id: id(`rfi-msg-${key}`), rfi_id: id(`rfi-${r}`), author_id: uid[who], body, is_answer, created_at: at(when, is_answer ? "16:00" : "10:30") });
await upsert("rfi_messages", [
  said("a1", "a1", "site", "E-201 shows 1100 mm above the counter, but the backsplash ends at 900. Which one do we follow?", -1),
  said("a2", "a2", "site", "Should the joints run along the length or the width of the living room?", -7),
  said("a2r", "a2", "designer", "Along the length, starting from the main door. Keep a 3 mm joint.", -6, true),
  said("b1", "b1", "pm", "The duct needs 350 mm. Can the ceiling come down to 2550?", -24),
  said("b1r", "b1", "designer", "Yes, 2550 mm in both meeting rooms. Keep 2700 in the open office.", -23, true),
]);

// ── Tasks ───────────────────────────────────────────────────────────────────
const subteams = check("Reading sub-teams", await db.from("department_subteams").select("id, key").eq("department_id", design));
const concept = subteams.find((s) => s.key === "concept")?.id ?? null;
if (concept) await upsert("subteam_members", [{ subteam_id: concept, user_id: uid.designer }], "subteam_id,user_id");
const task = (key, deptKey, title, status, assignee, creator, due, project_id = null, extra = {}) => ({ id: id(`task-${key}`), department_id: dept(deptKey), title, status, assignee_id: uid[assignee],
  created_by: uid[creator], project_id, start_date: day(due - 4), due_date: day(due), created_at: at(due - 6), done_at: status === "done" ? at(due) : null, ...extra });
await upsert("tasks", [
  task("d1", "design", "Clinic concept: two layout options", "in_progress", "designer", "designer", 3, C, { subteam_id: concept }),
  task("d2", "design", "Café counter detail drawing", "todo", "designer", "designer", 6, D),
  task("d3", "design", "Update GFC-A-101 with the skylight", "done", "designer", "designer", -5, A),
  task("p1", "procurement", "Get three quotes for glass partitions", "in_progress", "buyer", "buyer", 2, B),
  task("p2", "procurement", "Follow up the last 60 bags of cement", "todo", "buyer", "buyer", -1, A),
  task("m1", "project_management", "Weekly progress call with Mr. Krishnan", "todo", "pm", "director", 1, A),
  task("m2", "project_management", "Snag list, level 2 partitions", "in_progress", "site", "director", 4, B),
  task("m3", "project_management", "Confirm the clinic's handover date", "todo", "pm", "director", 5, C),
  task("m4", "project_management", "Site safety walk", "done", "site", "director", -3, A),
  task("f1", "finance", "Reconcile vendor advances", "in_progress", "accounts", "financehead", 2),
  task("f2", "finance", "TDS challan for last month", "todo", "accounts", "financehead", 7),
]);

// ── Approvals ───────────────────────────────────────────────────────────────
// Saving the rows above started approvals of its own, with nobody as the
// requester. Replace them with each item's real history, on today's stages.
check("Clearing automatic approvals", await db.from("approval_requests").delete().not("id", "is", null));
const allStages = check("Reading approval stages", await db.from("approval_stages").select("*").order("position"));
const GIVEN_BY = {
  order: ["financehead", "director"], pettycash: ["cofounder", "director"], change_order: ["designer"], retention_early: ["cofounder"],
};
const requests = [];
const decisions = [];
/** `given` stages are approved; then it waits, is rejected with `reason`, or (all given) is approved. */
function approval(flow, itemKey, requester, project_id, amount, raised, given, reason = null) {
  const stages = allStages.filter((s) => s.flow_id === flow)
    .map((s) => ({ stage_id: s.id, label: s.label, approver: s.approver, role_id: s.role_id, block_own: s.block_own }));
  const n = given === "all" ? stages.length : given;
  const rid = id(`approval-${flow}-${itemKey}`);
  const finished = n >= stages.length;
  requests.push({ id: rid, flow_id: flow, item_id: id(itemKey), requester: uid[requester], project_id, amount, stages, created_at: at(raised, "12:00"),
    current: finished ? Math.max(0, stages.length - 1) : n, status: reason ? "rejected" : finished ? "approved" : "pending" });
  const decide = (i, decision, note) => decisions.push({ id: id(`decision-${rid}-${i}`), request_id: rid, stage_index: i, stage_label: stages[i].label,
    decided_by: uid[(GIVEN_BY[flow] ?? ["director"])[i] ?? "director"], decision, note, decided_at: at(Math.min(0, raised + i + 1), "09:30") });
  for (let i = 0; i < Math.min(n, stages.length); i++) decide(i, "approved", null);
  if (reason && !finished) decide(n, "rejected", reason);
}
for (const v of ["balaji", "kaveri", "nirmal", "tiles", "ply", "gypsum", "cooling", "oldtimer"]) approval("vendor", `vendor-${v}`, "buyer", null, null, -110, "all");
approval("vendor", "vendor-glass", "buyer", null, null, -2, 0);
approval("vendor", "vendor-quick", "buyer", null, null, -20, 0, "No GST number. Ask them for it and add them again.");
if (interior) {
  for (const [k, p, when] of [["a", A, -102], ["b", B, -80], ["d", D, -32], ["e", E, -282]]) approval("brief", `brief-${k}`, "designer", p, null, when, "all");
  approval("brief", "brief-c", "designer", C, null, -1, 0);
}
approval("budget", "budget-A", "pm", A, null, -57, "all");
approval("budget", "budget-B", "pm", B, null, -43, "all");
approval("budget", "budget-B-v2", "pm", B, null, -1, 0);
approval("budget", "budget-E", "pm", E, null, -226, "all");
for (const [k, p, when] of [["a1", A, -50], ["a2", A, -32], ["a3", A, -9], ["b1", B, -38], ["b2", B, -8], ["e1", E, -220], ["a5", A, -16], ["b4", B, -22]]) approval("intent", `intent-${k}`, "pm", p, null, when, "all");
approval("intent", "intent-a4", "pm", A, null, -1, 0);
approval("intent", "intent-b3", "pm", B, null, -15, 0, "Order two now and two after the terrace slab is ready.");
for (const [k, p, when] of [["a1", A, -47], ["a3", A, -29], ["b1", B, -35], ["b2", B, -6], ["e1", E, -215], ["b4", B, -20]]) approval("order", `po-${k}`, "buyer", p, orderTotal[k], when, "all");
approval("order", "po-a2", "buyer", A, orderTotal.a2, -2, 0);
approval("order", "po-a5", "buyer", A, orderTotal.a5, -1, 0);
approval("order", "po-a4", "buyer", A, orderTotal.a4, -4, 1);
approval("advance", "po-a1", "pm", A, 20000, -43, "all");
approval("advance", "po-b1", "pm", B, 30000, -1, 0);
for (const [k, p, when] of [["a1", A, -24], ["a2", A, -11], ["b1", B, -15], ["b2", B, -3], ["e1", E, -189]]) approval("invoice", `invoice-${k}`, "pm", p, invoices[k].total, when, "all");
approval("invoice", "invoice-a3", "pm", A, invoices.a3.total, -2, 0);
approval("invoice", "invoice-b3", "pm", B, invoices.b3.total, -8, 0, "Billed for 60 sqm that has not been delivered yet.");
approval("payment", "payment-a1", "pm", A, invoices.a1.payable, -20, "all");
approval("payment", "payment-a2", "pm", A, 30000, -5, "all");
approval("payment", "payment-b1", "pm", B, 80000, -2, 0);
approval("payment", "payment-e1", "pm", E, invoices.e1.payable, -180, "all");
approval("retention_early", "retention-e1", "director", E, invoices.e1.held, -2, 0);
approval("pettycash", "petty-taxi", "site", A, 640, -1, 0);
approval("pettycash", "petty-lunch", "pm", B, 1850, -2, 1);
for (const [k, who, amount, when, p] of [["print", "designer", 780, -5, B], ["courier", "buyer", 320, thisMonth(9), null], ["fuel", "site", 1200, thisMonth(12), A], ["snacks", "staff", 450, -34, null]])
  approval("pettycash", `petty-${k}`, who, p, amount, when, "all");
approval("pettycash", "petty-personal", "staff", null, 2100, -8, 0, "For your own use, not a project or office cost");
approval("pettycash", "petty-pooja", "director", A, 1500, -3, 0);
approval("change_order", "change-a1", "pm", A, null, -2, 0);
approval("change_order", "change-a2", "pm", A, null, -48, "all");
approval("change_order", "change-b1", "pm", B, null, -21, 0, "Would fail the acoustic target in the brief");
await upsert("approval_requests", requests);
await upsert("approval_decisions", decisions);

// The rows above announced themselves all at once. Start from this morning's reminder instead.
check("Clearing notifications", await db.from("notifications").delete().not("id", "is", null));
const told = (who, kind, title, body, href, when, read = false) => ({ id: id(`told-${who}-${title}`), user_id: uid[who], kind, title, body, href, key: `demo:${title}`,
  created_at: at(when, "10:15"), pushed_at: at(when, "10:15"), read_at: read ? at(when, "10:40") : null });
const board = (key) => (key === "design" ? "/design/tasks" : `/departments/${dept(key)}/tasks`);
check("Saving notifications", await db.from("notifications").insert([
  told("buyer", "result", "Approved: Purchase order · PO-007", "By Vikram Shetty", `/projects/${B}/orders/${id("po-b2")}`, -4),
  told("buyer", "result", "Refused: Vendor in the directory · QuickFix Contractors", "By Vikram Shetty: No GST number. Ask them for it and add them again.", "/procurement/vendors", -19, true),
  told("pm", "order", "Goods received: PO-003", "Decor Ceilings & Partitions · Lakeside Office Fit-out", `/projects/${B}/orders/${id("po-b1")}`, -6),
  told("pm", "result", "Refused: Vendor invoice · SM-INV-0003", "By Vikram Shetty: Billed for 60 sqm that has not been delivered yet.", `/projects/${B}/finance`, -7, true),
  told("site", "task", "Task for you: Snag list, level 2 partitions", `Lakeside Office Fit-out · due ${day(4).split("-").reverse().join("/")}`, board("project_management"), -2),
  told("site", "question", "Answered: Tile joint direction in the living room", "Green Meadows Villa · Along the length, starting from the main door. Keep a 3 mm joint.", `/projects/${A}`, -6, true),
  told("designer", "question", "Question for you: Switch height in the kitchen", "Green Meadows Villa", `/projects/${A}`, -1),
  told("accounts", "task", "Task for you: Reconcile vendor advances", `due ${day(2).split("-").reverse().join("/")}`, board("finance"), -4),
  told("staff", "result", "Refused: Petty cash or personal expense · Phone cover and charger", "By Leela Thomas: For your own use, not a project or office cost", "/pettycash", -7),
]));
check("Sending the morning reminder", await db.rpc("remind_waiting_approvals"));

const waitingNow = requests.filter((r) => r.status === "pending").length;
console.log(`✓ Test ERP reset to the demo: ${PEOPLE.length} logins (…@example.com), 5 projects, ${requests.length} approvals (${waitingNow} waiting).`);
console.log("  Logins:", PEOPLE.map(([k, name]) => `${email(k)} (${name})`).join(", "));
