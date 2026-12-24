import { timingSafeEqual } from "node:crypto";

import { NextResponse } from "next/server";

import { createAdminClient } from "@/core/supabase/admin";
import { readPushSettings, sendPush } from "@/modules/notifications/push";

export const dynamic = "force-dynamic";

type Row = {
  subscription_id: string;
  endpoint: string;
  p256dh: string;
  auth: string;
  notification_id: string;
  title: string;
  body: string | null;
  about: string | null;
};

/** Called by the database when there are new notifications (0123): sends them as pop-ups. */
export async function POST(request: Request) {
  const settings = await readPushSettings();
  const given = Buffer.from(request.headers.get("authorization") ?? "");
  const expected = Buffer.from(`Bearer ${settings?.secret ?? ""}`);
  if (!settings || given.length !== expected.length || !timingSafeEqual(given, expected)) {
    return NextResponse.json({ error: "Not allowed" }, { status: 401 });
  }

  const admin = createAdminClient();
  const { data, error } = await admin.rpc("claim_push_batch");
  if (error) return NextResponse.json({ error: error.message }, { status: 500 });

  const rows = (data ?? []) as Row[];
  const results = await Promise.all(
    rows.map((r) =>
      sendPush(settings, r, {
        title: r.title,
        body: r.body,
        url: `/n/${r.notification_id}`,
        // A newer one about the same thing replaces the older on screen.
        tag: r.about ?? r.notification_id,
      })
    )
  );
  const gone = rows.filter((_, i) => results[i] === "gone").map((r) => r.subscription_id);
  if (gone.length) await admin.from("push_subscriptions").delete().in("id", gone);
  return NextResponse.json({ sent: results.filter((r) => r === "sent").length, gone: gone.length });
}
