"use server";

import { revalidatePath } from "next/cache";
import { cookies } from "next/headers";

import { requireUser } from "@/core/auth/get-user";
import { DEVICE_COOKIE } from "@/modules/notifications/device-cookie";
import { createClient } from "@/core/supabase/server";
import { ensurePushSettings, sendPush } from "@/modules/notifications/push";

type Result = { ok: true } | { ok: false; error: string };

/** Mark one read, for a click in the bell. */
export async function readNotification(id: string): Promise<void> {
  const supabase = await createClient();
  await supabase.rpc("open_notification", { p_id: id });
  revalidatePath("/", "layout");
}

export async function readAllNotifications(): Promise<void> {
  const supabase = await createClient();
  await supabase.rpc("mark_notifications_read");
  revalidatePath("/", "layout");
}

/** The key a browser needs before it can accept pop-ups from this site. */
export async function getPushKey(): Promise<{ ok: true; key: string } | { ok: false; error: string }> {
  await requireUser();
  try {
    return { ok: true, key: (await ensurePushSettings()).public_key };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : "Pop-ups could not be set up." };
  }
}

/** Remember this browser for the signed-in person. `hello` sends a first pop-up to prove it works. */
export async function savePushDevice(
  device: { endpoint: string; p256dh: string; auth: string },
  hello: boolean
): Promise<Result> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("save_push_subscription", {
    p_endpoint: device.endpoint,
    p_p256dh: device.p256dh,
    p_auth: device.auth,
  });
  if (error) {
    return {
      ok: false,
      error: error.code === "23514" ? "This browser's pop-ups aren't supported. Try Chrome, Edge or Safari." : error.message,
    };
  }
  // Signing out reads this to stop pop-ups on a shared computer.
  (await cookies()).set(DEVICE_COOKIE, device.endpoint, {
    httpOnly: true,
    secure: true,
    sameSite: "lax",
    path: "/",
    maxAge: 400 * 24 * 60 * 60,
  });
  if (hello) {
    const sent = await sendPush(await ensurePushSettings(), device, {
      title: "Pop-ups are on",
      body: "Studio-Masons ERP will notify you on this device.",
      url: "/dashboard",
      tag: "hello",
    });
    if (sent !== "sent") return { ok: false, error: "Pop-ups are on, but the first one could not be sent. Turn them off and on again." };
  }
  return { ok: true };
}

export async function removePushDevice(endpoint: string): Promise<void> {
  const supabase = await createClient();
  await supabase.rpc("remove_push_subscription", { p_endpoint: endpoint });
  (await cookies()).delete(DEVICE_COOKIE);
}
