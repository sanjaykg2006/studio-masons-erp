/**
 * Dates and times as people in India read them. The server runs on UTC, so a
 * plain toLocaleString() there prints times 5½ hours early (and, late at night,
 * the previous day).
 */
export const TIME_ZONE = "Asia/Kolkata";

/** e.g. "22/12/2026, 12:09:30" */
export const indiaDateTime = (iso: string): string =>
  new Date(iso).toLocaleString("en-GB", { timeZone: TIME_ZONE });

/** e.g. "22/12/2026" */
export const indiaDate = (iso: string): string =>
  new Date(iso).toLocaleDateString("en-GB", { timeZone: TIME_ZONE });
