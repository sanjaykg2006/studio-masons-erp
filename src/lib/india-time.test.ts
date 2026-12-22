import { describe, expect, it } from "vitest";

import { indiaDate, indiaDateTime } from "@/lib/india-time";

describe("India time", () => {
  it("shows a UTC time 5½ hours later", () => {
    expect(indiaDateTime("2026-12-22T06:39:30Z")).toBe("22/12/2026, 12:09:30");
  });

  it("rolls over to the next day after 18:30 UTC", () => {
    expect(indiaDate("2026-12-22T18:29:00Z")).toBe("22/12/2026");
    expect(indiaDate("2026-12-22T18:31:00Z")).toBe("23/12/2026");
  });
});
