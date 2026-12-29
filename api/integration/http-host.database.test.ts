import { request } from "node:http";
import { Pool } from "pg";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { alice, clientId, issuer, jwksUrl, provisionFixtures, role, syntheticIssuer, webhookSecret } from "./fixtures/workos";
import type { LocalHostOptions } from "./hosts/contracts";
import { localDatabaseURL } from "./localDatabase";

const admin = new Pool({ connectionString: localDatabaseURL, max: 1 });
const workos = await syntheticIssuer();
const isWorker = process.env.REFWATCH_CONTRACT_HOST === "worker";
const startHost = isWorker
  ? (await import("./hosts/worker")).startWorkerHost
  : async (options: LocalHostOptions) => (await import("./hosts/node")).startNodeHost({ ...options, poolSize: 1 });
const options = {
  databaseURL: localDatabaseURL,
  workosClientId: clientId,
  workosIssuer: issuer,
  workosWebhookSecret: webhookSecret,
  openAIAPIKey: "local-openai-fixture",
  writesEnabled: true,
  lifecycleEnabled: true,
};

beforeAll(async () => {
  const activation = await admin.query("select 1 from workos_activation");
  if (activation.rowCount === 0) await provisionFixtures(admin, isWorker ? "staging" : "local");
});
afterAll(async () => admin.end());

describe("HTTP stream lifecycle", () => {
  it("releases the database and delivers a first chunk before the upstream ends", async () => {
    let finishUpstream = () => {};
    const upstreamDone = new Promise<void>((resolve) => { finishUpstream = resolve; });
    let upstreamClosed = false;
    const host = await startHost({
      ...options,
      async intercepts(request) {
        if (request.url === jwksUrl) return workos.jwks();
        expect(request.url).toBe("https://api.openai.com/v1/responses");
        expect(request.headers.get("Authorization")).toBe("Bearer local-openai-fixture");
        const payload = await request.json() as { stream: boolean; store: boolean };
        expect(payload).toMatchObject({ stream: true, store: false });
        const output = new ReadableStream<Uint8Array>({
          async start(controller) {
            controller.enqueue(new TextEncoder().encode("data: first\n\n"));
            await upstreamDone;
            upstreamClosed = true;
            controller.close();
          },
        });
        return new Response(output, { headers: { "Content-Type": "text/event-stream" } });
      },
    });
    try {
      const readiness = await fetch(`${host.url}/health/ready`);
      expect(readiness.status).toBe(200);
      await expect(readiness.json()).resolves.toMatchObject({
        status: "ready",
        access_mode: "read_write",
        database_identity: isWorker ? "verified" : "not_required",
        worker_version_id: isWorker ? expect.stringMatching(/^[0-9a-f-]{36}$/) : "local-node",
      });
      const headers = { Authorization: `Bearer ${await workos.token(alice)}`, "Content-Type": "application/json" };
      const me = await fetch(`${host.url}/api/me`, { headers });
      expect(me.status).toBe(200);
      await expect(me.json()).resolves.toMatchObject({ workosUserId: alice });

      const stream = await fetch(`${host.url}/api/assistant/responses`, {
        headers,
        method: "POST",
        body: JSON.stringify({ input: "fixture" }),
        signal: AbortSignal.timeout(5000),
      });
      expect(stream.status).toBe(200);
      expect(stream.headers.get("Content-Type")).toBe("text/event-stream");
      const reader = stream.body!.getReader();
      expect(new TextDecoder().decode((await reader.read()).value)).toBe("data: first\n\n");
      expect(upstreamClosed).toBe(false);
      // Node has a one-connection pool. A second authenticated read must not
      // wait for the long-lived stream to finish on either host.
      const concurrent = await fetch(host.url + "/api/me", { headers, signal: AbortSignal.timeout(3000) });
      expect(concurrent.status).toBe(200);
      await concurrent.body?.cancel();
      if (isWorker) await expect.poll(() => runtimeConnections()).toBe(0);
      finishUpstream();
      await expect(reader.read()).resolves.toMatchObject({ done: true });
    } finally {
      finishUpstream();
      await host.close();
    }
  });

  it("cancels the upstream body when the client disconnects from an SSE response", async () => {
    let cancelled = false;
    const host = await startHost({
      ...options,
      async intercepts(request) {
        if (request.url === jwksUrl) return workos.jwks();
        expect(request.url).toBe("https://api.openai.com/v1/responses");
        await request.text();
        const stream = new ReadableStream<Uint8Array>({
          start(controller) { controller.enqueue(new TextEncoder().encode("data: fixture\n\n")); },
          cancel() { cancelled = true; },
        });
        return new Response(stream, { headers: { "Content-Type": "text/event-stream" } });
      },
    });
    try {
      const token = await workos.token(alice);
      await new Promise<void>((resolve, reject) => {
        const outgoing = request(`${host.url}/api/assistant/responses`, {
          method: "POST",
          headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
          timeout: 5000,
        }, (response) => {
          response.on("error", reject);
          if (response.statusCode !== 200) {
            response.resume();
            reject(new Error(`Expected SSE response, received ${response.statusCode}`));
            return;
          }
          response.once("data", () => {
            // A socket reset guarantees a disconnect even if an HTTP client normally drains bodies.
            response.socket.resetAndDestroy();
            resolve();
          });
        });
        outgoing.on("error", reject);
        outgoing.once("timeout", () => outgoing.destroy(new Error("SSE connection timed out")));
        outgoing.end(JSON.stringify({ input: "fixture" }));
      });
      await expect.poll(() => cancelled).toBe(true);
    } finally {
      await host.close();
    }
  });

  afterEach(async () => { await expect.poll(() => runtimeConnections()).toBe(0); });
});

if (isWorker) describe("local workerd release boundary", () => {
  it.each([
    { expectedMarker: "wrong-marker" },
    { expectedBranchId: "wrong-branch" },
    { expectedRoleId: "wrong-role" },
    { deploymentEnvironment: "production" as const },
    { omitHyperdrive: true },
  ])("rejects database target drift %j before a database operation", async (misconfiguration) => {
    const host = await startHost({ ...options, ...misconfiguration });
    try {
      expect((await fetch(`${host.url}/health`)).status).toBe(200);
      const readiness = await fetch(`${host.url}/health/ready`);
      expect(readiness.status).toBe(503);
      expect(readiness.headers.get("Cache-Control")).toBe("no-store");
      await expect(readiness.json()).resolves.toMatchObject({ status: "not_ready", database: "unavailable" });
      await expect.poll(() => runtimeConnections()).toBe(0);
    } finally {
      await host.close();
    }
  });

  it("rejects an overprivileged runtime role before readiness succeeds", async () => {
    const host = await startHost(options);
    try {
      expect((await fetch(`${host.url}/health/ready`)).status).toBe(200);
      await admin.query(`grant update (workos_user_id) on public.app_users to ${role}`);
      try {
        const readiness = await fetch(`${host.url}/health/ready`);
        expect(readiness.status).toBe(503);
        await expect.poll(() => runtimeConnections()).toBe(0);
      } finally {
        await admin.query(`revoke update (workos_user_id) on public.app_users from ${role}`);
      }
      expect((await fetch(`${host.url}/health/ready`)).status).toBe(200);
    } finally {
      await host.close();
    }
  });

  it("fails closed when a served release has no version metadata", async () => {
    const host = await startHost({ ...options, omitVersionMetadata: true });
    try {
      expect((await fetch(`${host.url}/health`)).status).toBe(503);
    } finally {
      await host.close();
    }
  });
});

async function runtimeConnections(): Promise<number> {
  const result = await admin.query<{ count: number }>(
    "select count(*)::int as count from pg_stat_activity where usename = $1 and datname = current_database()",
    [role],
  );
  return result.rows[0]!.count;
}
