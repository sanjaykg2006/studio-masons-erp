"use client";

import { CircleAlert, X } from "lucide-react";

/**
 * Why the last action failed. Pinned to the bottom of the window, so it is seen
 * wherever on a long page the button was. Stays until closed or the next try.
 */
export function ErrorNotice({ error, onDismiss }: { error: string | null; onDismiss: () => void }) {
  if (!error) return null;
  return (
    <div className="pointer-events-none fixed inset-x-0 bottom-4 z-[60] flex justify-center px-4 print:hidden">
      <div
        role="alert"
        className="border-destructive bg-background text-destructive pointer-events-auto flex max-h-[40vh] w-full max-w-xl items-start gap-3 overflow-y-auto rounded-md border-2 px-4 py-3 text-sm shadow-lg"
      >
        <CircleAlert className="mt-0.5 size-4 shrink-0" />
        <p className="min-w-0 flex-1 font-medium break-words whitespace-pre-line">{error}</p>
        <button
          type="button"
          onClick={onDismiss}
          aria-label="Close this message"
          className="hover:bg-destructive/10 -m-1 shrink-0 rounded p-1"
        >
          <X className="size-4" />
        </button>
      </div>
    </div>
  );
}
