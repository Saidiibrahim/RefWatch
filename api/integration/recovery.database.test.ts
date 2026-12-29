import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { migrate } from "drizzle-orm/node-postgres/migrator";
import { Client, Pool, type PoolClient } from "pg";
import { expect, it } from "vitest";
import { createApp } from "../src/app";
import { createDatabase } from "../src/db/client";
import { matchBundleInput } from "../src/routes/matches";
import type { Runtime } from "../src/types";
import {
  alice, clientId, eventBody, grants, issuer, jwksUrl, role, signedRequest, syntheticIssuer, webhookSecret,
} from "./fixtures/workos";
import { localDatabaseURL } from "./localDatabase";

const run = promisify(execFile);
const migrationsFolder = fileURLToPath(new URL("../src/db/migrations/", import.meta.url));
const revokedSubject = "user_RecoveryRevoked";
const pendingSubject = "user_RecoveryPending";
const removedSubject = "user_RecoveryRemoved";
const subjects = [alice, revokedSubject, pendingSubject, removedSubject];

it("restores an isolated backup and reconciles identity and device writes before reopening", async () => {
  const suffix = randomUUID().replaceAll("-", "").slice(0, 16);
  const sourceName = `recovery_source_${suffix}`;
  const restoredName = `recovery_restored_${suffix}`;
  const roleName = `recovery_runtime_${suffix}`;
  const sourceURL = databaseURL(sourceName);
  const restoredURL = databaseURL(restoredName);
  const source = new Pool({ connectionString: sourceURL.href });
  const restored = new Pool({ connectionString: restoredURL.href });
  const runtimeSource = new Pool({ connectionString: databaseURL(sourceName, roleName).href });
  const runtimeRestored = new Pool({ connectionString: databaseURL(restoredName, roleName).href });
  const admin = new Client({ connectionString: localDatabaseURL });
  const scratch = await mkdtemp(join(tmpdir(), "refwatch-recovery-"));
  const archive = join(scratch, "candidate.dump");

  try {
    await admin.connect();
    await admin.query(`CREATE DATABASE "${sourceName}"`);
    await admin.query(`CREATE DATABASE "${restoredName}"`);
    await admin.query(`CREATE ROLE "${roleName}" LOGIN`);
    await usingConnection(source, async (client) => {
      await migrate(createDatabase(client), { migrationsFolder });
    });
    await source.query(grants.replaceAll(role, roleName));
    await source.query(
      "insert into workos_activation (client_id,issuer,environment) values ($1,$2,'local')",
      [clientId, issuer],
    );
    await source.query(
      "insert into app_users (workos_client_id,workos_user_id,email,display_name) select $1, subject, 'ref@example.invalid', 'Fixture' from unnest($2::text[]) as subject",
      [clientId, subjects],
    );

    const authority = await syntheticIssuer();
    const tokens = await Promise.all(subjects.map(subject => authority.token(subject)));
    const bearer = new Map(subjects.map((subject, index) => [subject, tokens[index]!]));
    const fixture = await readFile(new URL("./fixtures/refwatch-scheduled-successor.json", import.meta.url), "utf8");
    const beforeBackup = matchBundleInput.parse(JSON.parse(fixture));
    const fixtureId = beforeBackup.match.scheduled_match_id!;
    const sourceAPI = api(runtimeSource, authority, "source", true, true);
    const aliceToken = bearer.get(alice)!;
    const owner = await sourceAPI.get("/api/me", aliceToken);
    expect(owner).toMatchObject({ workosUserId: alice });
    const ownerId = (owner as { appUserId: string }).appUserId;
    const catalogPath = "/api/reference-catalog/teams?seasonYear=2026";
    const catalog = await sourceAPI.get(catalogPath, aliceToken);
    expect(catalog).not.toEqual([]);

    expect((await sourceAPI.send("/api/scheduled-matches", aliceToken, {
      method: "POST",
      body: JSON.stringify({
        id: fixtureId, home_team_name: beforeBackup.match.home_team_name,
        away_team_name: beforeBackup.match.away_team_name, kickoff_at: beforeBackup.match.completed_at,
      }),
    })).status).toBe(200);
    const uploadBefore = upload(fixture, "recovery-before-backup");
    const originalReceipt = await ingest(sourceAPI, aliceToken, uploadBefore);
    const originalHistory = await sourceAPI.get("/api/matches", aliceToken);
    expect(originalHistory).toEqual([expect.objectContaining({
      match: expect.objectContaining({
        id: beforeBackup.match.id, owner_id: ownerId, scheduled_match_id: fixtureId,
      }),
      events: beforeBackup.events.map((event, sequence) => expect.objectContaining({ id: event.id, sequence })),
    })]);

    const dumpStart = performance.now();
    await run("pg_dump", ["--format=custom", "--file", archive, "--dbname", sourceURL.href], { timeout: 10_000 });
    const dumpMs = Math.round(performance.now() - dumpStart);

    const afterAcknowledged = laterUpload(beforeBackup, "recovery-acknowledged");
    const afterLostReceipt = laterUpload(beforeBackup, "recovery-lost-receipt");
    const acknowledged = await ingest(sourceAPI, aliceToken, afterAcknowledged.init);
    expect(acknowledged).toMatchObject({ match_id: afterAcknowledged.matchId });
    const lostResponse = await sourceAPI.send("/api/matches/ingest", aliceToken, afterLostReceipt.init);
    expect(lostResponse.status).toBe(200);
    await lostResponse.body?.cancel();
    expect((await source.query("select count(*)::int as count from matches")).rows[0]?.count).toBe(3);
    const committed = await source.query("select key, request_hash from idempotency_keys order by key");
    expect(committed.rowCount).toBe(3);

    const pendingToken = bearer.get(pendingSubject)!;
    const pending = await sourceAPI.get("/api/me", pendingToken) as { appUserId: string };
    const requested = await sourceAPI.send("/api/me/deletion-request", pendingToken, {
      method: "POST", body: JSON.stringify({ appUserId: pending.appUserId, workosUserId: pendingSubject }),
    });
    expect(requested.status).toBe(202);
    const pendingReceipt = await requested.json() as { requestedAt: string };

    const changedDate = new Date().toISOString();
    expect((await source.query("update app_users set access_revoked_at = $1 where workos_user_id = $2",
      [changedDate, revokedSubject])).rowCount).toBe(1);
    const deletion = eventBody(removedSubject, "user.deleted", "RecoveryRemoved", changedDate);
    expect((await sourceAPI.webhook(deletion)).status).toBe(200);
    const unadmittedDeletion = eventBody("user_RecoveryUnadmitted", "user.deleted", "RecoveryUnadmitted", changedDate);
    expect((await sourceAPI.webhook(unadmittedDeletion)).status).toBe(200);
    const sourceHistory = await sourceAPI.get("/api/matches", aliceToken);
    expect(sourceHistory).toHaveLength(3);

    // Fence every product and lifecycle write on the source before taking a
    // final inventory. Keep the restored API fenced until identity is reconciled.
    const sourceFenced = api(runtimeSource, authority, "fenced-source", false, false);
    expect((await sourceFenced.send("/api/matches/ingest", aliceToken, uploadBefore)).status).toBe(503);
    expect((await sourceFenced.webhook(deletion)).status).toBe(503);
    const restoreStart = performance.now();
    await run("pg_restore", [
      "--exit-on-error", "--single-transaction", "--no-owner", "--no-acl", "--dbname", restoredURL.href, archive,
    ], { timeout: 10_000 });
    const restoreMs = Math.round(performance.now() - restoreStart);
    await restored.query(grants.replaceAll(role, roleName));
    expect((await restored.query("select current_database() as name")).rows[0]?.name).toBe(restoredName);
    expect((await restored.query("select count(*)::int as count from matches")).rows[0]?.count).toBe(1);
    expect((await restored.query("select count(*)::int as count from account_deletion_requests")).rows[0]?.count).toBe(0);
    expect((await restored.query("select count(*)::int as count from workos_events")).rows[0]?.count).toBe(0);

    const restoreFenced = api(runtimeRestored, authority, "fenced-restore", false, false);
    for (const token of bearer.values()) expect((await restoreFenced.send("/api/me", token)).status).toBe(503);
    expect((await restoreFenced.webhook(deletion)).status).toBe(503);

    await reconcileIdentity(source, restored);
    const fallback = api(runtimeRestored, authority, "read-only-fallback", false, true);
    expect(await fallback.get("/api/me", aliceToken)).toEqual(owner);
    expect(await fallback.get(catalogPath, aliceToken)).toEqual(catalog);
    expect(await fallback.get("/api/matches", aliceToken)).toEqual(originalHistory);
    expect((await fallback.send("/api/matches/ingest", aliceToken, afterAcknowledged.init)).status).toBe(503);
    for (const subject of [revokedSubject, removedSubject]) {
      const denial = await fallback.send("/api/me", bearer.get(subject)!);
      expect(denial.status).toBe(403);
      expect(await denial.json()).toEqual({ error: "account_disabled" });
    }
    const deniedPending = await fallback.send("/api/me", pendingToken);
    expect(deniedPending.status).toBe(403);
    expect(await deniedPending.json()).toEqual({ error: "account_deletion_pending", ...pendingReceipt });
    expect((await fallback.webhook(deletion)).status).toBe(200);
    expect((await fallback.webhook(unadmittedDeletion)).status).toBe(200);
    await expect(restored.query("insert into app_users (workos_client_id,workos_user_id) values ($1,'user_RecoveryUnadmitted')",
      [clientId])).rejects.toThrow("previously deleted WorkOS subject cannot be admitted");

    const contraction = await readFile(new URL("../operations/retire-capture.sql", import.meta.url), "utf8");
    await restored.query(contraction);
    const resumed = api(runtimeRestored, authority, "restored-candidate", true, true);
    expect((await resumed.send("/health/ready", aliceToken)).status).toBe(200);
    expect(await ingest(resumed, aliceToken, uploadBefore)).toEqual(originalReceipt);
    for (const later of [afterAcknowledged, afterLostReceipt]) {
      const received = await ingest(resumed, aliceToken, later.init);
      expect(received).toMatchObject({ match_id: later.matchId });
      expect(await ingest(resumed, aliceToken, later.init)).toEqual(received);
    }
    expect(withoutWriteTimestamps(await resumed.get("/api/matches", aliceToken)))
      .toEqual(withoutWriteTimestamps(sourceHistory));
    expect((await restored.query("select key, request_hash from idempotency_keys order by key")).rows).toEqual(committed.rows);
    expect((await restored.query("select count(*)::int as count from mutation_outbox_events")).rows[0]?.count).toBe(0);

    console.info("Recovery timings for disposable PostgreSQL in milliseconds", {
      dump: dumpMs, restore: restoreMs, restoreToReconciledService: Math.round(performance.now() - restoreStart),
    });
  } finally {
    await Promise.all([source.end(), restored.end(), runtimeSource.end(), runtimeRestored.end()]);
    try {
      await admin.query(`DROP DATABASE IF EXISTS "${sourceName}"`);
      await admin.query(`DROP DATABASE IF EXISTS "${restoredName}"`);
      await admin.query(`DROP ROLE IF EXISTS "${roleName}"`);
    } finally {
      await admin.end();
      await rm(scratch, { recursive: true, force: true });
    }
  }
});

function databaseURL(name: string, user = "postgres"): URL {
  const url = new URL(localDatabaseURL);
  url.pathname = name;
  url.username = user;
  return url;
}

async function usingConnection<T>(pool: Pool, work: (client: PoolClient) => Promise<T>): Promise<T> {
  const client = await pool.connect();
  try {
    return await work(client);
  } finally {
    client.release();
  }
}

function api(pool: Pool, authority: Awaited<ReturnType<typeof syntheticIssuer>>, releaseId: string,
  writesEnabled: boolean, lifecycleEnabled: boolean) {
  const app = createApp();
  const runtime: Runtime = {
    environment: "local", releaseId, writesEnabled, lifecycleEnabled,
    workosClientId: clientId, workosIssuer: issuer, workosWebhookSecret: webhookSecret,
    fetch: async (input) => {
      if (input !== jwksUrl) throw new Error("Unexpected outbound request in recovery test");
      return authority.jwks();
    },
    withDb: (work) => usingConnection(pool, (client) => work(createDatabase(client))),
  };

  function send(path: string, token: string, init?: RequestInit) {
    const headers = new Headers(init?.headers);
    headers.set("Authorization", `Bearer ${token}`);
    if (init?.body) headers.set("Content-Type", "application/json");
    return app.request(path, { ...init, headers }, runtime);
  }

  return {
    send,
    async get(path: string, token: string): Promise<unknown> {
      const response = await send(path, token);
      expect(response.status, path).toBe(200);
      return response.json();
    },
    webhook: (body: string) => app.request("/webhooks/workos", signedRequest(body), runtime),
  };
}

function upload(body: string, key: string): RequestInit {
  return { method: "POST", body, headers: { "Idempotency-Key": key } };
}

function laterUpload(before: ReturnType<typeof matchBundleInput.parse>, key: string) {
  const matchId = randomUUID();
  const body = JSON.stringify({
    ...before,
    match: { ...before.match, id: matchId },
    periods: [],
    events: [],
    metrics: null,
  });
  return { matchId, init: upload(body, key) };
}

async function ingest(service: ReturnType<typeof api>, token: string, init: RequestInit): Promise<unknown> {
  const response = await service.send("/api/matches/ingest", token, init);
  expect(response.status).toBe(200);
  return response.json();
}

function withoutWriteTimestamps(history: unknown): unknown {
  // Reconciliation reconstructs writes whose receipts were outside the
  // backup. Their new server timestamps are part of the new receipts.
  const matchIds = (history as Array<{ match: { id: string } }>).slice()
    .sort((left, right) => left.match.id.localeCompare(right.match.id));
  return JSON.parse(JSON.stringify(matchIds, (key, value) =>
    ["updated_at", "created_at", "generated_at"].includes(key) ? undefined : value,
  )) as unknown;
}

async function reconcileIdentity(source: Pool, restored: Pool) {
  // The disposable source remains the authority for state committed after
  // the backup. Copy exact synthetic identities, timestamps and receipts
  // under the fence without exposing the restored target to callers.
  const accounts = await source.query<{
    id: string; workos_user_id: string; workos_client_id: string;
    access_revoked_at: string | null; deleted_at: string | null;
    email: string | null; display_name: string | null; email_verified: boolean | null;
    avatar_url: string | null; updated_at: string;
  }>(`select id,workos_user_id,workos_client_id,access_revoked_at::text,deleted_at::text,
      email,display_name,email_verified,avatar_url,updated_at::text from app_users
    where access_revoked_at is not null or deleted_at is not null`);
  const pending = await source.query<{ app_user_id: string; requested_at: string; completed_at: string | null }>(
    "select app_user_id,requested_at::text,completed_at::text from account_deletion_requests",
  );
  const events = await source.query<{
    client_id: string; event_id: string; subject: string; kind: string; payload_hash: string; processed_at: string;
  }>("select client_id,event_id,subject,kind,payload_hash,processed_at::text from workos_events where kind = 'user.deleted'");
  expect([accounts.rowCount, pending.rowCount, events.rowCount]).toEqual([2, 1, 2]);

  await usingConnection(restored, async (target) => {
    await target.query("BEGIN");
    try {
      for (const row of accounts.rows) {
        expect((await target.query(`update app_users
          set access_revoked_at = $4, deleted_at = $5,
              email = $6, display_name = $7, email_verified = $8, avatar_url = $9, updated_at = $10
          where id = $1 and workos_user_id = $2 and workos_client_id = $3`,
        [row.id, row.workos_user_id, row.workos_client_id, row.access_revoked_at, row.deleted_at,
          row.email, row.display_name, row.email_verified, row.avatar_url, row.updated_at])).rowCount).toBe(1);
      }
      for (const row of pending.rows) {
        await target.query("insert into account_deletion_requests (app_user_id,requested_at,completed_at) values ($1,$2,$3)",
          [row.app_user_id, row.requested_at, row.completed_at]);
      }
      for (const row of events.rows) {
        await target.query("insert into workos_events (client_id,event_id,subject,kind,payload_hash,processed_at) values ($1,$2,$3,$4,$5,$6)",
          [row.client_id, row.event_id, row.subject, row.kind, row.payload_hash, row.processed_at]);
      }
      await target.query("COMMIT");
    } catch (error) {
      await target.query("ROLLBACK");
      throw error;
    }
  });
}
