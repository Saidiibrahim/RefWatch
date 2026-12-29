import { describe, expect, it, vi } from "vitest";
import { alice, clientId, eventBody, issuer, signedRequest, webhookSecret } from "../integration/fixtures/workos";
import { createApp } from "../src/app";
import worker from "../src/index";
import { testRuntime } from "./helpers/runtime";

const bindings = {
  REFWATCH_ENV: "staging",
  CF_VERSION_METADATA: { id: "0190f8f4-5914-7b6c-9d6a-469a29f92f22", tag: "", timestamp: "" },
};

describe("emergency write gate", () => {
  it.each([
    ["POST", "/api/matches/ingest"],
    ["DELETE", "/api/matches/0190f8f4-5914-7b6c-9d6a-469a29f93301"],
    ["POST", "/api/scheduled-matches"],
    ["DELETE", "/api/scheduled-matches/0190f8f4-5914-7b6c-9d6a-469a29f93301"],
    ["POST", "/api/match-assessments"],
    ["DELETE", "/api/match-assessments/0190f8f4-5914-7b6c-9d6a-469a29f93301"],
    ["POST", "/api/teams"],
    ["DELETE", "/api/teams/0190f8f4-5914-7b6c-9d6a-469a29f93301"],
    ["POST", "/api/competitions"],
    ["DELETE", "/api/competitions/0190f8f4-5914-7b6c-9d6a-469a29f93301"],
    ["POST", "/api/venues"],
    ["DELETE", "/api/venues/0190f8f4-5914-7b6c-9d6a-469a29f93301"],
    ["POST", "/api/assistant/responses"],
    ["POST", "/api/match-sheet/parse"],
  ])("fails closed before auth or route handling when WRITE_MODE is missing for %s %s", async (method, path) => {
    const response = await worker.fetch(new Request("http://localhost" + path, { method }), bindings);
    expect(response.status).toBe(503);
    expect(response.headers.get("Cache-Control")).toBe("no-store");
    expect(response.headers.get("Retry-After")).toBe("300");
    await expect(response.json()).resolves.toEqual({ error: "writes_temporarily_disabled" });
  });

  it.each([" ENABLED ", "DISABLED", "disable-typo", ""])("denies WRITE_MODE %j", async (mode) => {
    const response = await worker.fetch(
      new Request("http://localhost/api/matches/ingest", { method: "POST" }),
      { ...bindings, WRITE_MODE: mode },
    );
    expect(response.status).toBe(503);
  });

  it("keeps health and protected reads available", async () => {
    const health = await worker.fetch(new Request("http://localhost/health"), bindings);
    const protectedRead = await worker.fetch(new Request("http://localhost/api/me"), bindings);
    expect(health.status).toBe(200);
    expect(protectedRead.status).toBe(401);
  });

  it("allows mutations to reach authentication when explicitly enabled", async () => {
    const response = await worker.fetch(
      new Request("http://localhost/api/matches/ingest", { method: "POST" }),
      { ...bindings, WRITE_MODE: "enabled" },
    );
    expect(response.status).toBe(401);
  });

  it("keeps the lifecycle stopped unless configured with a signing secret", async () => {
    const response = await worker.fetch(
      new Request("http://localhost/webhooks/workos", { method: "POST" }),
      { ...bindings, WORKOS_EVENTS_MODE: "enabled" },
    );
    expect(response.status).toBe(503);
    expect(response.headers.get("Retry-After")).toBe("300");
    await expect(response.json()).resolves.toEqual({ error: "lifecycle_temporarily_disabled" });
  });

  it("evaluates webhook signatures with product writes disabled and lifecycle enabled", async () => {
    const response = await worker.fetch(
      new Request("http://localhost/webhooks/workos", { method: "POST" }),
      { ...bindings, WORKOS_EVENTS_MODE: "enabled", WORKOS_WEBHOOK_SECRET: "test-signing-secret" },
    );
    expect(response.status).toBe(400);
  });

  it.each([
    ["client ID", { workosIssuer: issuer }],
    ["issuer", { workosClientId: clientId }],
  ] as const)("returns a retryable 503 before database access when the WorkOS %s is missing", async (_, config) => {
    const runtime = testRuntime({ ...config, lifecycleEnabled: true, workosWebhookSecret: webhookSecret });
    const withDb = vi.spyOn(runtime, "withDb");
    const body = eventBody(alice, "user.updated", "MissingConfig", new Date().toISOString());
    const response = await createApp().request("/webhooks/workos", signedRequest(body), runtime);

    expect(response.status).toBe(503);
    expect(response.headers.get("Retry-After")).toBe("300");
    expect(response.headers.get("Cache-Control")).toBe("no-store");
    await expect(response.json()).resolves.toEqual({ error: "service_unavailable" });
    expect(withDb).not.toHaveBeenCalled();
  });
});
