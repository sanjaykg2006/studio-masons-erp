/**
 * Pure input validation for the petty cash and personal expense forms. Kept out
 * of actions.ts (a "use server" file) so it can be unit-tested directly. Gives a
 * clear up-front message; the database remains the real guard.
 */
import type { PettyCashKind } from "@/modules/pettycash/types";

const KINDS: readonly PettyCashKind[] = ["expense", "reimbursement", "float"];

export function validatePettyCash(input: { amount: number; kind: string; hasFile: boolean }): string | null {
  if (!(Number.isFinite(input.amount) && input.amount > 0)) return "Enter an amount.";
  if (!(KINDS as readonly string[]).includes(input.kind)) {
    return "Choose whether this is a reimbursement or a cash float.";
  }
  if (input.kind === "expense" && !input.hasFile) return "Attach the bill or receipt.";
  return null;
}
