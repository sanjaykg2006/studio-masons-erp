"use client";

import { useRouter } from "next/navigation";
import { useEffect, useRef, useState, useTransition } from "react";
import { Bell } from "lucide-react";

import { useRealtimeRefresh } from "@/core/hooks/use-live-refresh";
import { indiaDateTime } from "@/lib/india-time";
import { cn } from "@/lib/utils";
import { Button } from "@/components/ui/button";
import { readAllNotifications, readNotification } from "@/modules/notifications/actions";
import { PopupSwitch } from "@/modules/notifications/components/popup-switch";
import type { AppNotification } from "@/modules/notifications/types";

/** The bell in the top bar: what happened, and this device's pop-up switch. */
export function NotificationBell({
  userId,
  items,
  unread,
}: {
  userId: string;
  items: AppNotification[];
  unread: number;
}) {
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [, startTransition] = useTransition();
  const box = useRef<HTMLDivElement>(null);

  useRealtimeRefresh(`notifications:${userId}`, [{ table: "notifications", filter: `user_id=eq.${userId}` }]);

  useEffect(() => {
    if (!open) return;
    const outside = (e: PointerEvent) => {
      if (!box.current?.contains(e.target as Node)) setOpen(false);
    };
    const escape = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    document.addEventListener("pointerdown", outside);
    document.addEventListener("keydown", escape);
    return () => {
      document.removeEventListener("pointerdown", outside);
      document.removeEventListener("keydown", escape);
    };
  }, [open]);

  const go = (n: AppNotification) => {
    setOpen(false);
    router.push(n.href);
    if (!n.read_at) startTransition(() => readNotification(n.id));
  };

  return (
    <div ref={box} className="sm:relative">
      <Button
        variant="ghost"
        size="icon"
        className="relative"
        aria-label={unread ? `Notifications, ${unread} unread` : "Notifications"}
        aria-expanded={open}
        onClick={() => setOpen((o) => !o)}
      >
        <Bell className="size-5" />
        {unread > 0 && (
          <span className="bg-primary text-primary-foreground absolute -top-0.5 -right-0.5 min-w-4 rounded-full px-1 text-center text-[10px] leading-4 font-medium">
            {unread > 99 ? "99+" : unread}
          </span>
        )}
      </Button>

      {open && (
        <div
          role="dialog"
          aria-label="Notifications"
          className="bg-popover text-popover-foreground absolute inset-x-3 top-14 z-40 flex max-h-[75vh] flex-col rounded-md border shadow-lg sm:inset-x-auto sm:top-full sm:right-0 sm:mt-2 sm:w-96"
        >
          <div className="flex items-center justify-between gap-2 border-b px-3 py-2">
            <h2 className="text-sm font-semibold">Notifications</h2>
            {unread > 0 && (
              <Button size="sm" variant="ghost" onClick={() => startTransition(() => readAllNotifications())}>
                Mark all read
              </Button>
            )}
          </div>
          <div className="min-h-0 flex-1 overflow-y-auto">
            {items.length === 0 ? (
              <p className="text-muted-foreground p-4 text-sm">
                Nothing yet. Approvals, tasks, questions and PO news for you will show here.
              </p>
            ) : (
              <ul className="divide-y">
                {items.map((n) => (
                  <li key={n.id}>
                    <button
                      type="button"
                      onClick={() => go(n)}
                      className="hover:bg-muted/50 flex w-full gap-2 px-3 py-2.5 text-left"
                    >
                      <span
                        className={cn("mt-1.5 size-2 shrink-0 rounded-full", n.read_at ? "bg-transparent" : "bg-primary")}
                      />
                      <span className="min-w-0">
                        <span className={cn("block text-sm break-words", !n.read_at && "font-medium")}>
                          {n.title}
                          {!n.read_at && <span className="sr-only"> (unread)</span>}
                        </span>
                        {n.body && <span className="text-muted-foreground block text-xs break-words">{n.body}</span>}
                        <span className="text-muted-foreground block text-[11px]">{indiaDateTime(n.created_at)}</span>
                      </span>
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </div>
          <PopupSwitch userId={userId} />
        </div>
      )}
    </div>
  );
}
