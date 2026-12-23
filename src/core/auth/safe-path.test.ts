import { describe, expect, it } from "vitest";

import { safePath } from "@/core/auth/safe-path";

describe("safePath", () => {
  it("keeps pages of this app", () => {
    expect(safePath("/projects/1?tab=2")).toBe("/projects/1?tab=2");
  });
  it("refuses other sites", () => {
    for (const p of ["//evil.com", "/\\evil.com", "https://evil.com", "", null, undefined])
      expect(safePath(p)).toBe("/dashboard");
  });
});
