import "server-only";

import { createClient } from "@/core/supabase/server";
import type { AppNotification } from "@/modules/notifications/types";

/** The signed-in person's latest notifications, and how many are unread. */
export async function getMyNotifications(): Promise<{ items: AppNotification[]; unread: number }> {
  const supabase = await createClient();
  const [{ data }, { count }] = await Promise.all([
    supabase
      .from("notifications")
      .select("id, kind, title, body, href, created_at, read_at")
      .order("created_at", { ascending: false })
      .limit(30),
    supabase.from("notifications").select("id", { count: "exact", head: true }).is("read_at", null),
  ]);
  return { items: (data ?? []) as AppNotification[], unread: count ?? 0 };
}
