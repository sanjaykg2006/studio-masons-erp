/** Only ever send people to a page of this app: "//other-site" and full
 * addresses fall back to the dashboard. */
export function safePath(path: string | null | undefined): string {
  return path && /^\/(?![/\\])/.test(path) ? path : "/dashboard";
}
