// Shows the ERP's pop-ups, also while the ERP is closed. It stores nothing and
// never touches page requests.
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", (event) => event.waitUntil(self.clients.claim()));

self.addEventListener("push", (event) => {
  let m = {};
  try {
    m = event.data ? event.data.json() : {};
  } catch {
    // An unreadable message still has to show something, or the browser complains.
  }
  event.waitUntil(
    self.registration.showNotification(m.title || "Studio-Masons ERP", {
      body: m.body || "",
      icon: "/icon-192.png",
      badge: "/badge-96.png",
      tag: m.tag,
      renotify: !!m.tag,
      data: { url: m.url || "/dashboard" },
    })
  );
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const url = new URL(event.notification.data.url, self.location.origin);
  if (url.origin !== self.location.origin) return;
  event.waitUntil(
    (async () => {
      const [open] = await self.clients.matchAll({ type: "window" });
      if (open) {
        try {
          await open.focus();
          await open.navigate(url.href);
          return;
        } catch {
          // That tab can't be steered; open a new one.
        }
      }
      await self.clients.openWindow(url.href);
    })()
  );
});
