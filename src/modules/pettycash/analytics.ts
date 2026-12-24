/**
 * Pure petty-cash and expense totals for the Expenses and Finance pages. No I/O,
 * so it is unit-tested directly and safe in client components.
 */
import type { PettyCashEntry } from "@/modules/pettycash/types";

/** Today in India as YYYY-MM-DD. The server runs on UTC; without this the day
 * would change at 5:30 am instead of midnight. */
export function todayInIndia(now: Date = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(now);
}

type Total = { count: number; amount: number };

export type PettyCashSummary = {
  awaitingApproval: Total;
  awaitingPayment: Total;
  /** Paid in the current calendar month. */
  paidThisMonth: Total;
};

export function summarizePettyCash(entries: PettyCashEntry[], today: string): PettyCashSummary {
  const total = (list: PettyCashEntry[]): Total => ({
    count: list.length,
    amount: list.reduce((sum, e) => sum + (Number(e.amount) || 0), 0),
  });
  const month = today.slice(0, 7);
  return {
    awaitingApproval: total(entries.filter((e) => e.status === "pending_approval")),
    awaitingPayment: total(entries.filter((e) => e.status === "pending_accounts")),
    paidThisMonth: total(
      entries.filter(
        (e) => e.status === "paid" && e.paid_at && todayInIndia(new Date(e.paid_at)).slice(0, 7) === month
      )
    ),
  };
}
