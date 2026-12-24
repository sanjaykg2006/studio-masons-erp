"use client";

import { useEffect, useState, useTransition } from "react";
import { BellRing } from "lucide-react";

import { Button } from "@/components/ui/button";
import { getPushKey, removePushDevice, savePushDevice } from "@/modules/notifications/actions";

type State = "checking" | "off" | "on" | "blocked" | "iphone" | "unsupported";

/** Whose pop-ups this browser shows, so another person signing in here starts with them off. */
const OWNER = "erp-popups-for";
const owner = () => {
  try {
    return localStorage.getItem(OWNER);
  } catch {
    return null;
  }
};
const setOwner = (id: string | null) => {
  try {
    if (id) localStorage.setItem(OWNER, id);
    else localStorage.removeItem(OWNER);
  } catch {
    // Private browsing: they just have to turn pop-ups on again next time.
  }
};

const device = (sub: PushSubscription) => {
  const { keys } = sub.toJSON();
  return { endpoint: sub.endpoint, p256dh: keys?.p256dh ?? "", auth: keys?.auth ?? "" };
};
const keyBytes = (key: string) =>
  Uint8Array.from(atob(key.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));

async function currentState(userId: string): Promise<State> {
  if (!("serviceWorker" in navigator) || !("PushManager" in window) || !("Notification" in window)) {
    const apple = /iPhone|iPad/.test(navigator.userAgent) || (/Mac/.test(navigator.userAgent) && navigator.maxTouchPoints > 1);
    return apple ? "iphone" : "unsupported";
  }
  if (Notification.permission === "denied") return "blocked";
  const sub = await (await navigator.serviceWorker.getRegistration("/"))?.pushManager.getSubscription();
  if (!sub || Notification.permission !== "granted" || owner() !== userId) return "off";
  // Signing out forgets this browser on the server; tell it we're back.
  return (await savePushDevice(device(sub))).ok ? "on" : "off";
}

/** Turns pop-ups on or off for this device. */
export function PopupSwitch({ userId }: { userId: string }) {
  const [state, setState] = useState<State>("checking");
  const [error, setError] = useState<string | null>(null);
  const [pending, startTransition] = useTransition();

  useEffect(() => {
    let current = true;
    currentState(userId).then(
      (s) => current && setState(s),
      () => current && setState("off")
    );
    return () => {
      current = false;
    };
  }, [userId]);

  const turnOn = () =>
    startTransition(async () => {
      setError(null);
      try {
        // First, while the browser still counts this as the person's click.
        const answer = await Notification.requestPermission();
        if (answer !== "granted") return setState(answer === "denied" ? "blocked" : "off");
        const [key, reg] = await Promise.all([
          getPushKey(),
          navigator.serviceWorker.register("/sw.js").then(() => navigator.serviceWorker.ready),
        ]);
        if (!key.ok) return setError(key.error);
        // A fresh one: an old one may have been made with other keys.
        await (await reg.pushManager.getSubscription())?.unsubscribe();
        const sub = await reg.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: keyBytes(key.key),
        });
        const saved = await savePushDevice(device(sub));
        if (!saved.ok) return setError(saved.error);
        setOwner(userId);
        setState("on");
        // Shows them what a pop-up looks like here, or that the computer itself hides them.
        await reg.showNotification("Pop-ups are on", {
          body: "Studio-Masons ERP will notify you on this device.",
          icon: "/icon-192.png",
          tag: "hello",
          data: { url: "/dashboard" },
        });
      } catch {
        setError("Pop-ups could not be turned on. Check that this browser allows notifications, then try again.");
      }
    });

  const turnOff = () =>
    startTransition(async () => {
      setError(null);
      const sub = await (await navigator.serviceWorker.getRegistration("/"))?.pushManager.getSubscription();
      if (sub) {
        await removePushDevice(sub.endpoint);
        await sub.unsubscribe();
      }
      setOwner(null);
      setState("off");
    });

  if (state === "checking") return null;
  return (
    <div className="space-y-2 border-t p-3 text-xs">
      {state === "off" && (
        <Button size="sm" className="w-full" disabled={pending} onClick={turnOn}>
          <BellRing className="size-4" /> {pending ? "Turning on…" : "Turn on pop-ups on this device"}
        </Button>
      )}
      {state === "on" && (
        <div className="flex items-center justify-between gap-2">
          <span className="text-muted-foreground">Pop-ups are on for this device.</span>
          <Button size="sm" variant="outline" disabled={pending} onClick={turnOff}>
            Turn off
          </Button>
        </div>
      )}
      {state === "blocked" && (
        <p className="text-muted-foreground">
          Pop-ups are blocked in this browser. Allow notifications for this site in the browser&apos;s
          settings, then reload.
        </p>
      )}
      {state === "iphone" && (
        <p className="text-muted-foreground">
          For pop-ups on an iPhone or iPad: tap Share, then Add to Home Screen. Open the ERP from that
          icon and turn pop-ups on here.
        </p>
      )}
      {state === "unsupported" && (
        <p className="text-muted-foreground">This browser can&apos;t show pop-ups. Try Chrome or Edge.</p>
      )}
      {error && <p className="text-destructive">{error}</p>}
    </div>
  );
}
