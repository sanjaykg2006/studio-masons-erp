import "server-only";

import { randomBytes } from "node:crypto";

import webpush from "web-push";

import { env } from "@/core/config/env";
import { createAdminClient } from "@/core/supabase/admin";

export type PushSettings = { public_key: string; private_key: string; site_url: string; secret: string };
type Target = { endpoint: string; p256dh: string; auth: string };
export type PushMessage = { title: string; body: string | null; url: string; tag: string };

/** This deployment's own address: the live site, or the test site's fixed branch address. */
function siteUrl(): string {
  const host =
    process.env.VERCEL_ENV === "production"
      ? process.env.VERCEL_PROJECT_PRODUCTION_URL
      : process.env.VERCEL_BRANCH_URL;
  const url = host ? `https://${host}` : env.NEXT_PUBLIC_SITE_URL;
  if (!url) throw new Error("Pop-ups need this site's address (NEXT_PUBLIC_SITE_URL).");
  return url.replace(/\/$/, "");
}

export async function readPushSettings(): Promise<PushSettings | null> {
  const { data, error } = await createAdminClient()
    .from("push_settings")
    .select("public_key, private_key, site_url, secret")
    .maybeSingle();
  if (error) throw new Error(`Could not read the pop-up settings: ${error.message}`);
  return data as PushSettings | null;
}

/** The sending keys, made once by whoever turns pop-ups on first. */
export async function ensurePushSettings(): Promise<PushSettings> {
  const admin = createAdminClient();
  const site_url = siteUrl();
  const existing = await readPushSettings();
  if (!existing) {
    const keys = webpush.generateVAPIDKeys();
    // Two people at the same moment: the first one's keys stand.
    const { error } = await admin.from("push_settings").upsert(
      {
        only_row: true,
        public_key: keys.publicKey,
        private_key: keys.privateKey,
        site_url,
        secret: randomBytes(32).toString("hex"),
      },
      { onConflict: "only_row", ignoreDuplicates: true }
    );
    if (error) throw new Error(`Could not set pop-ups up: ${error.message}`);
    const made = await readPushSettings();
    if (!made) throw new Error("Could not set pop-ups up.");
    return made;
  }
  if (existing.site_url !== site_url) {
    await admin.from("push_settings").update({ site_url }).eq("only_row", true);
  }
  return { ...existing, site_url };
}

/** Send one pop-up. "gone" means that browser has turned them off for good. */
export async function sendPush(
  settings: PushSettings,
  to: Target,
  message: PushMessage
): Promise<"sent" | "gone" | "failed"> {
  try {
    await webpush.sendNotification(
      { endpoint: to.endpoint, keys: { p256dh: to.p256dh, auth: to.auth } },
      JSON.stringify(message),
      {
        vapidDetails: {
          subject: settings.site_url,
          publicKey: settings.public_key,
          privateKey: settings.private_key,
        },
        TTL: 24 * 60 * 60,
        urgency: "high",
        timeout: 10_000,
      }
    );
    return "sent";
  } catch (err) {
    const status = (err as { statusCode?: number }).statusCode;
    if (status === 404 || status === 410) return "gone";
    console.error("Pop-up not sent:", status ?? "", err instanceof Error ? err.message : err);
    return "failed";
  }
}
