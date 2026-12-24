import type { MetadataRoute } from "next";

/** Lets phones add the ERP to the home screen; iPhones need that for pop-ups. */
export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "Studio-Masons ERP",
    short_name: "Masons ERP",
    description: "Internal ERP for Studio-Masons.",
    start_url: "/dashboard",
    display: "standalone",
    background_color: "#ffffff",
    theme_color: "#ffffff",
    icons: [
      { src: "/icon-192.png", sizes: "192x192", type: "image/png" },
      { src: "/icon-512.png", sizes: "512x512", type: "image/png" },
    ],
  };
}
