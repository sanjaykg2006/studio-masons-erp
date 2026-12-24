import { describe, expect, it } from "vitest";

import { summarizePettyCash, todayInIndia } from "@/modules/pettycash/analytics";
import type { PettyCashEntry } from "@/modules/pettycash/types";

const entry = (over: Partial<PettyCashEntry>): PettyCashEntry => ({
  id: Math.random().toString(36),
  created_by: "u1",
  created_name: "Someone",
  project_id: null,
  project_name: null,
  category_name: "Travel",
  kind: "reimbursement",
  amount: 100,
  description: null,
  spent_on: "2026-09-01",
  file_path: null,
  status: "pending_approval",
  reject_reason: null,
  created_at: "2026-09-01T05:00:00Z",
  mine: true,
  approval_id: null,
  stage_label: null,
  can_approve: false,
  can_pay: false,
  can_reject: false,
  paid_at: null,
  ...over,
});

describe("todayInIndia", () => {
  it("rolls over at Indian midnight, not UTC midnight", () => {
    // 20:00 UTC on the 10th is 01:30 on the 11th in India.
    expect(todayInIndia(new Date("2026-09-10T20:00:00Z"))).toBe("2026-09-11");
    expect(todayInIndia(new Date("2026-09-10T18:00:00Z"))).toBe("2026-09-10");
  });
});

describe("summarizePettyCash", () => {
  it("totals what waits for approval, for payment, and what was paid this month", () => {
    const s = summarizePettyCash(
      [
        entry({ amount: 500 }),
        entry({ amount: 70 }),
        entry({ amount: 300, status: "pending_accounts" }),
        entry({ amount: 400, status: "paid", paid_at: "2026-09-07T06:00:00Z" }),
        entry({ amount: 90, status: "paid", paid_at: "2026-08-30T06:00:00Z" }), // last month
        entry({ amount: 60, status: "paid", paid_at: "2026-08-31T20:00:00Z" }), // 1 Sep in India
        entry({ amount: 999, status: "rejected" }),
      ],
      "2026-09-11"
    );
    expect(s.awaitingApproval).toEqual({ count: 2, amount: 570 });
    expect(s.awaitingPayment).toEqual({ count: 1, amount: 300 });
    expect(s.paidThisMonth).toEqual({ count: 2, amount: 460 });
  });
});
