import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { access, appendFile, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as pause } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { migrate } from "drizzle-orm/node-postgres/migrator";
import { Pool } from "pg";
import { expect, it } from "vitest";
import { createApp } from "../src/app";
import { createDatabase } from "../src/db/client";
import type { Runtime } from "../src/types";
import {
  alice, clientId, eventBody, grants, issuer, jwksUrl, role, signedRequest, syntheticIssuer, webhookSecret,
} from "./fixtures/workos";
import "./localDatabase";

const run = promisify(execFile);
const migrationsFolder = fileURLToPath(new URL("../src/db/migrations/", import.meta.url));
const restorePoint = "refwatch_pitr_checkpoint";
const marker = "refwatch:local:pitr";
const branchId = "local-pitr";
const pendingSubject = "user_PITRPending";
const completedSubject = "user_PITRCompleted";
const revokedSubject = "user_PITRRevoked";
const admittedSubject = "user_PITRNewAdmission";
const authority = () => syntheticIssuer();

it("recovers acknowledged product and identity changes from a base backup and archived WAL with the source stopped", async () => {
  const scratch = await mkdtemp(join(tmpdir(), "refwatch-pitr-"));
  const sourceDirectory = join(scratch, "source");
  const restoreDirectory = join(scratch, "restore");
  const archive = join(scratch, "wal");
  const sourcePort = await freePort();
  let targetPort = await freePort();
  while (targetPort === sourcePort) targetPort = await freePort();
  const pool = (port: number, user = "postgres") => new Pool({
    connectionString: `postgresql://${user}@127.0.0.1:${port}/postgres?sslmode=disable`, connectionTimeoutMillis: 2_000,
  });
  const source = pool(sourcePort);
  const sourceRuntime = pool(sourcePort, role);
  const restored = pool(targetPort);
  const restoredRuntime = pool(targetPort, role);
  let sourceStopped = false;

  try {
    await mkdir(archive);
    await pg("initdb", "-D", sourceDirectory, "-U", "postgres", "-A", "trust", "--no-locale", "-E", "UTF8");
    const archiveArgument = shellQuote(archive);
    await configure(sourceDirectory, {
      listen_addresses: "127.0.0.1",
      unix_socket_directories: "",
      archive_mode: "on",
      archive_command: `cp "%p" ${archiveArgument}/"%f"`,
      wal_level: "replica",
    });
    await start(sourceDirectory, sourcePort);

    const migrator = await source.connect();
    try {
      await migrate(createDatabase(migrator), { migrationsFolder });
    } finally {
      migrator.release();
    }
    await source.query(`create role ${role} login`);
    await source.query(grants);
    await source.query("insert into runtime_database_markers (marker,branch_id,environment) values ($1,$2,'local')",
      [marker, branchId]);
    await source.query("insert into workos_activation (client_id,issuer,environment) values ($1,$2,'local')",
      [clientId, issuer]);
    const accountIds = new Map<string, string>();
    async function admit(subject: string) {
      const id = randomUUID();
      await source.query("insert into app_users (id, workos_client_id, workos_user_id) values ($1,$2,$3)",
        [id, clientId, subject]);
      accountIds.set(subject, id);
    }
    for (const subject of [alice, pendingSubject, completedSubject, revokedSubject]) await admit(subject);

    const backupStart = performance.now();
    await pg("pg_basebackup", "-D", restoreDirectory, "-h", "127.0.0.1", "-p", String(sourcePort), "-U", "postgres",
      "--wal-method=none", "--checkpoint=fast", "--no-password");
    const baseBackupMs = Math.round(performance.now() - backupStart);

    const workos = await authority();
    const sourceAPI = appAPI(sourceRuntime, workos, true, true);
    const aliceToken = await workos.token(alice);
    const matchId = randomUUID();
    const lostId = randomUUID();
    const lateId = randomUUID();
    const created = await expectJSON(sourceAPI.send("/api/matches/ingest", aliceToken,
      matchUpload(matchId, "new", 1, null)), 200) as { updated_at: string };
    const edited = await expectJSON(sourceAPI.send("/api/matches/ingest", aliceToken,
      matchUpload(matchId, "edited", 2, created.updated_at)), 200) as { updated_at: string };
    const lostUpload = matchUpload(lostId, "no-response", 3, null);
    const lostResponse = await sourceAPI.send("/api/matches/ingest", aliceToken, lostUpload);
    expect(lostResponse.status).toBe(200);
    await lostResponse.body?.cancel();
    const lostReceipt = (await source.query("select response_body from idempotency_keys where key='no-response'"))
      .rows[0]?.response_body;
    expect(lostReceipt).toMatchObject({ match_id: lostId, updated_at: expect.any(String) });

    await admit(admittedSubject);
    const admittedId = accountIds.get(admittedSubject);
    const pendingToken = await workos.token(pendingSubject);
    const completedToken = await workos.token(completedSubject);
    function requestDeletion(subject: string, token: string) {
      return expectJSON(sourceAPI.send("/api/me/deletion-request", token, {
        method: "POST", body: JSON.stringify({ appUserId: accountIds.get(subject), workosUserId: subject }),
      }), 202);
    }
    const pendingReceipt = await requestDeletion(pendingSubject, pendingToken) as { requestedAt: string };
    const now = new Date().toISOString();
    await source.query("update app_users set access_revoked_at=$1 where workos_user_id=$2", [now, revokedSubject]);
    await expectJSON(sourceAPI.send("/api/matches/ingest", completedToken,
      matchUpload(randomUUID(), "to-be-erased", 1, null)), 200);
    await requestDeletion(completedSubject, completedToken);
    const deleted = eventBody(completedSubject, "user.deleted", "PITRFulfilled", now);
    expect((await sourceAPI.webhook(deleted)).status).toBe(200);
    const completedId = accountIds.get(completedSubject)!;
    const completedReceipt = await fulfillDeletion(source, completedId);

    const point = (await source.query<{ wal: string }>("select pg_walfile_name(pg_create_restore_point($1)) as wal",
      [restorePoint])).rows[0]!.wal;
    await expectJSON(sourceAPI.send("/api/matches/ingest", aliceToken, matchUpload(lateId, "outside-target", 4, null)), 200);
    const tail = (await source.query<{ wal: string }>(
      "select pg_walfile_name(pg_current_wal_insert_lsn()) as wal",
    )).rows[0]!.wal;
    await source.query("select pg_switch_wal()");
    // WAL containing the recovery point and the excluded transaction must be
    // available before shutting down the source.
    for (const segment of new Set([point, tail])) {
      await until(() => access(join(archive, segment)).then(() => true, () => false));
    }

    await Promise.all([sourceRuntime.end(), source.end()]);
    await pg("pg_ctl", "-D", sourceDirectory, "-w", "-t", "15", "-m", "fast", "stop");
    sourceStopped = true;

    await configure(restoreDirectory, {
      archive_mode: "off",
      restore_command: `cp ${archiveArgument}/"%f" "%p"`,
      primary_conninfo: "",
      recovery_target_name: restorePoint,
      recovery_target_timeline: "current",
      recovery_target_action: "promote",
    });
    await writeFile(join(restoreDirectory, "recovery.signal"), "");
    const recoverStart = performance.now();
    await start(restoreDirectory, targetPort);
    await until(async () =>
      (await restored.query("select not pg_is_in_recovery() as promoted")).rows[0]?.promoted === true,
    );
    const recoveryMs = Math.round(performance.now() - recoverStart);

    const fenced = appAPI(restoredRuntime, workos, false, false);
    expect((await fenced.send("/api/me", aliceToken)).status).toBe(503);
    expect((await fenced.send("/api/matches/ingest", aliceToken, lostUpload)).status).toBe(503);
    expect((await fenced.webhook(deleted)).status).toBe(503);
    const recoveredMatches = await restored.query(
      "select id,home_score from matches order by home_score",
    );
    expect(recoveredMatches.rows).toEqual([{ id: matchId, home_score: 2 }, { id: lostId, home_score: 3 }]);
    expect((await restored.query("select key from idempotency_keys order by key")).rows)
      .toEqual([{ key: "edited" }, { key: "new" }, { key: "no-response" }]);
    expect((await restored.query(`select count(*)::int as count from workos_events
      where kind='user.deleted' and subject=$1`, [completedSubject])).rows[0]?.count).toBe(1);
    expect(await deletionReceipt(restored, completedId)).toEqual(completedReceipt);
    expect(await deletionReceipt(restored, accountIds.get(pendingSubject)!))
      .toEqual(expect.objectContaining({ completed_at: null }));

    // A compatible read-only release proves the recovered account boundaries
    // before product writes resume on the isolated target.
    const readOnly = appAPI(restoredRuntime, workos, false, true);
    expect(await expectJSON(readOnly.send("/api/me", await workos.token(admittedSubject)), 200))
      .toMatchObject({ appUserId: admittedId });
    expect(await expectJSON(readOnly.send("/api/me", pendingToken), 403))
      .toEqual({ error: "account_deletion_pending", ...pendingReceipt });
    for (const token of [await workos.token(revokedSubject), completedToken]) {
      expect(await expectJSON(readOnly.send("/api/me", token), 403)).toEqual({ error: "account_disabled" });
    }
    expect(await expectJSON(readOnly.send("/api/matches", aliceToken), 200))
      .toEqual(expect.arrayContaining([expect.objectContaining({
        match: expect.objectContaining({ id: matchId, home_score: 2, updated_at: edited.updated_at }),
      })]));
    const resumed = appAPI(restoredRuntime, workos, true, true);
    expect(await expectJSON(resumed.send("/api/matches/ingest", aliceToken, lostUpload), 200)).toEqual(lostReceipt);
    expect((await restored.query("select id,home_score from matches order by home_score")).rows)
      .toEqual(recoveredMatches.rows);
    expect(await readFile(join(restoreDirectory, "test-server.log"), "utf8"))
      .toContain(`recovery stopping at restore point "${restorePoint}"`);
    console.info("PITR timings for disposable PostgreSQL in milliseconds", { baseBackup: baseBackupMs, recovery: recoveryMs });
  } finally {
    const closePools = [restored.end(), restoredRuntime.end()];
    if (!sourceStopped) closePools.push(source.end().catch(() => {}), sourceRuntime.end().catch(() => {}));
    await Promise.all(closePools);
    await stop(restoreDirectory);
    if (!sourceStopped) await stop(sourceDirectory);
    await rm(scratch, { recursive: true, force: true });
  }
}, 60_000);

function pg(command: string, ...args: string[]) {
  // The generated Worker environment types augment ProcessEnv. The local
  // PostgreSQL subprocesses need only executable lookup and locale settings.
  const env = { PATH: process.env.PATH ?? "", LC_ALL: "C", TZ: "UTC" } as unknown as NodeJS.ProcessEnv;
  return run(command, args, { env, timeout: 22_000 });
}

async function freePort(): Promise<number> {
  const server = createServer();
  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      server.close((error) => error || !address || typeof address === "string"
        ? reject(error ?? new Error("Missing loopback address"))
        : resolve(address.port));
    });
  });
}

function shellQuote(value: string) {
  return "'" + value.replaceAll("'", "'\\''") + "'";
}

async function configure(directory: string, parameters: Record<string, string>) {
  const config = Object.entries(parameters).map(([name, value]) => `${name} = '${value.replaceAll("'", "''")}'`);
  await appendFile(join(directory, "postgresql.conf"), "\n" + config.join("\n") + "\n");
}

async function start(directory: string, port: number) {
  try {
    await pg("pg_ctl", "-D", directory, "-l", join(directory, "test-server.log"),
      "-o", `-p ${port}`, "-w", "-t", "15", "start");
  } catch (error) {
    const log = await readFile(join(directory, "test-server.log"), "utf8").catch(() => "");
    throw new Error(`Disposable PostgreSQL start failed\n${log}`, { cause: error });
  }
}

async function stop(directory: string) {
  if (await access(join(directory, "postmaster.pid")).then(() => true, () => false)) {
    await pg("pg_ctl", "-D", directory, "-w", "-t", "15", "-m", "immediate", "stop");
  }
}

async function until(check: () => Promise<boolean>) {
  for (let attempt = 0; attempt < 100; attempt++) {
    if (await check()) return;
    await pause(100);
  }
  throw new Error("Timed out waiting for the disposable WAL archive or recovery");
}

function appAPI(pool: Pool, workos: Awaited<ReturnType<typeof authority>>, writesEnabled: boolean, lifecycleEnabled: boolean) {
  const app = createApp();
  const runtime: Runtime = {
    environment: "local", releaseId: "local-pitr", writesEnabled, lifecycleEnabled,
    workosClientId: clientId, workosIssuer: issuer, workosWebhookSecret: webhookSecret,
    fetch: async (input) => {
      if (input !== jwksUrl) throw new Error("Unexpected outbound request in PITR test");
      return workos.jwks();
    },
    async withDb(work) {
      const connection = await pool.connect();
      try { return await work(createDatabase(connection)); } finally { connection.release(); }
    },
  };
  return {
    send(path: string, token: string, init?: RequestInit) {
      const headers = new Headers(init?.headers);
      headers.set("Authorization", `Bearer ${token}`);
      if (init?.body) headers.set("Content-Type", "application/json");
      return app.request(path, { ...init, headers }, runtime);
    },
    webhook: (body: string) => app.request("/webhooks/workos", signedRequest(body), runtime),
  };
}

function matchUpload(id: string, key: string, homeScore: number, base: string | null): RequestInit {
  return {
    method: "POST", headers: { "Idempotency-Key": key },
    body: JSON.stringify({
      base_updated_at: base,
      match: {
        id, completed_at: "2026-12-04T00:00:00.000Z", number_of_periods: 2,
        home_team_name: "Home", away_team_name: "Away", home_score: homeScore, away_score: 0,
        penalty_initial_rounds: 5,
      },
    }),
  };
}

async function expectJSON(response: Response | Promise<Response>, status: number): Promise<unknown> {
  const result = await response;
  const data = await result.json();
  expect(result.status, JSON.stringify(data)).toBe(status);
  return data;
}

async function deletionReceipt(pool: Pool, id: string) {
  return (await pool.query<{ requested_at: string; completed_at: string | null }>(
    "select requested_at::text,completed_at::text from account_deletion_requests where app_user_id=$1", [id],
  )).rows[0]!;
}

async function fulfillDeletion(pool: Pool, id: string) {
  const receipt = await deletionReceipt(pool, id);
  const sql = await readFile(new URL("../operations/fulfill-deletion.sql", import.meta.url), "utf8");
  const connection = await pool.connect();
  try {
    await connection.query("begin");
    await connection.query("set local row_security = off");
    await connection.query("select set_config('refwatch.deletion_target', $1, true)", [JSON.stringify({
      database_name: "postgres", operator_role: "postgres", environment: "local", branch_id: branchId, marker,
      client_id: clientId, issuer, user_id: completedSubject, app_user_id: id, requested_at: receipt.requested_at,
      deletion_event_id: "event_PITRFulfilled",
    })]);
    await connection.query(sql);
    await connection.query("commit");
  } finally {
    await connection.query("rollback");
    connection.release();
  }
  const completed = await deletionReceipt(pool, id);
  expect(completed.completed_at).toBeTruthy();
  return completed;
}
