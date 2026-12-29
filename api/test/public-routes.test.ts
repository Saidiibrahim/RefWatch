import { describe, expect, it } from "vitest";
import worker from "../src/index";

const id = "0190f8f4-5914-7b6c-9d6a-469a29f92f22";
const bindings = {
  REFWATCH_ENV: "staging",
  CF_VERSION_METADATA: { id, tag: "", timestamp: "" },
};

describe("public Worker routes", () => {
  it("exposes the served release on health without auth or database access", async () => {
    const response = await worker.fetch(new Request("http://localhost/health"), bindings);
    expect(response.status).toBe(200);
    expect(response.headers.get("Cache-Control")).toBe("no-store");
    await expect(response.json()).resolves.toEqual({
      status: "ok",
      environment: "staging",
      worker_version_id: id,
    });
  });

  it("fails closed before route handling without version metadata", async () => {
    const response = await worker.fetch(new Request("http://localhost/health"), {
      REFWATCH_ENV: "staging",
    });
    expect(response.status).toBe(503);
    await expect(response.json()).resolves.toEqual({ status: "not_ready" });
  });

  it("rejects unknown deployment environments", async () => {
    const response = await worker.fetch(new Request("http://localhost/health"), {
      ...bindings,
      REFWATCH_ENV: "production-typo",
    });
    expect(response.status).toBe(503);
  });

  it("fails readiness without Hyperdrive and retains the served release id", async () => {
    const response = await worker.fetch(new Request("http://localhost/health/ready"), bindings);
    expect(response.status).toBe(503);
    await expect(response.json()).resolves.toEqual({
      status: "not_ready",
      access_mode: "closed",
      database: "unavailable",
      worker_version_id: id,
    });
  });

  it.each(["/api/me", "/api/reference-catalog/teams?seasonYear=2026"])(
    "rejects unauthenticated reads at %s",
    async (path) => {
      const response = await worker.fetch(new Request("http://localhost" + path), bindings);
      expect(response.status).toBe(401);
    },
  );
});
