import { describe, expect, it } from "vitest";
import worker from "../src/index";

describe("retired release-selection headers", () => {
  it.each(["/health", "/health/ready", "/api/me", "/webhooks/workos"])(
    "rejects obsolete headers before Worker bindings or application handlers at %s",
    async (path) => {
      for (const name of ["Cloudflare-Workers-Version-Overrides", "X-RefWatch-Cutover-Token"]) {
        const response = await worker.fetch(new Request("http://localhost" + path, {
          headers: { [name]: "" },
        }), {});
        expect(response.status).toBe(403);
        expect(response.headers.get("Cache-Control")).toBe("no-store");
        await expect(response.json()).resolves.toEqual({ error: "cutover_version_override_forbidden" });
      }
    },
  );
});
