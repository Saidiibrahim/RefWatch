import { randomUUID } from "node:crypto";
import { readdir, readFile } from "node:fs/promises";
import { drizzle } from "drizzle-orm/node-postgres";
import { Hono } from "hono";
import { Client, Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import * as schema from "../src/db/schema";
import { matchAssessmentRoutes } from "../src/routes/matchAssessments";
import { matchRoutes } from "../src/routes/matches";
import type { Env, Variables } from "../src/types";
import { localDatabaseURL } from "./localDatabase";

const databaseName = `refwatch_match_assessment_${randomUUID().replaceAll("-", "")}`;
const admin = new Client({ connectionString: localDatabaseURL });
const databaseURL = new URL(localDatabaseURL);
databaseURL.pathname = `/${databaseName}`;
const pool = new Pool({ connectionString: databaseURL.toString(), max: 6 });
const db = drizzle(pool, { schema });
const owner = randomUUID();
const foreignOwner = randomUUID();
const testGate = 172141122;
const app = new Hono<{ Bindings: Env; Variables: Variables }>();
let databaseCreated = false;

app.use("*", async (c, next) => {
  const appUserId = c.req.header("X-Local-Owner") === "foreign" ? foreignOwner : owner;
  c.set("auth", { appUserId, workosUserId: "user_LocalAssessmentTest" });
  c.set("db", db);
  await next();
});
app.route("/matches", matchRoutes);
app.route("/assessments", matchAssessmentRoutes);

beforeAll(async () => {
  await admin.connect();
  await admin.query(`CREATE DATABASE "${databaseName}"`);
  databaseCreated = true;
  const migrations = new URL("../src/db/migrations/", import.meta.url);
  for (const name of (await readdir(migrations)).filter(x => /^\d{4}_.+\.sql$/.test(x)).sort()) {
    await pool.query(await readFile(new URL(name, migrations), "utf8"));
  }
  await pool.query(
    "INSERT INTO workos_activation (client_id, issuer, environment) VALUES ($1,$2,'local')",
    ["client_AssessmentTest", "https://api.workos.com/user_management/client_AssessmentTest"],
  );
  await pool.query(
    "INSERT INTO app_users (id, workos_client_id, workos_user_id) VALUES ($1,$3,'user_OwnerA'),($2,$3,'user_OwnerB')",
    [owner, foreignOwner, "client_AssessmentTest"],
  );

  // Hold precisely one write phase while the other HTTP request reaches its row lock.
  await pool.query(`
    CREATE FUNCTION pause_test_assessment_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF new.overall = 'held create' OR new.deleted_at IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(${testGate});
      END IF;
      RETURN new;
    END;
    $$;
    CREATE TRIGGER assessment_test_gate BEFORE INSERT OR UPDATE ON match_assessments
      FOR EACH ROW EXECUTE FUNCTION pause_test_assessment_mutation();
  `);
});

afterAll(async () => {
  try {
    await pool.end();
    if (databaseCreated) await admin.query(`DROP DATABASE "${databaseName}"`);
  } finally {
    await admin.end();
  }
});

describe("match and assessment deletion ordering against disposable PostgreSQL", () => {
  it("records deletion intent before a delayed first ingest without blocking other owners", async () => {
    const deletedMatch = randomUUID();
    const futureSchedule = randomUUID();
    expect((await ingestMatch(deletedMatch, futureSchedule)).status).toBe(403);
    expect((await deleteMatch(deletedMatch)).status).toBe(404);
    expect((await deleteMatch(deletedMatch)).status).toBe(404);
    await pool.query(
      "INSERT INTO scheduled_matches (id, owner_id, kickoff_at, home_team_name, away_team_name) VALUES ($1,$2,now(),'Home','Away')",
      [futureSchedule, owner],
    );
    const late = await ingestMatch(deletedMatch, futureSchedule);
    expect([late.status, await late.json()]).toEqual([409, { error: "match_deleted" }]);

    const otherMatch = randomUUID();
    expect((await deleteMatch(otherMatch, "foreign")).status).toBe(404);
    expect((await ingestMatch(otherMatch, null)).status).toBe(200);
  });

  it("retains a historical scheduled link during an edit and rejects new links to deleted fixtures", async () => {
    const schedule = randomUUID();
    const otherSchedule = randomUUID();
    const match = randomUUID();
    await pool.query(`
      INSERT INTO scheduled_matches (id, owner_id, kickoff_at, home_team_name, away_team_name)
      VALUES ($1,$3,now(),'Home','Away'),($2,$3,now(),'Other Home','Other Away')
    `, [schedule, otherSchedule, owner]);
    const created = await ingestMatch(match, schedule);
    expect(created.status).toBe(200);
    const receipt = await created.json() as { updated_at: string };
    await pool.query(
      "UPDATE scheduled_matches SET deleted_at = now() WHERE owner_id=$1 AND id=ANY($2::uuid[])",
      [owner, [schedule, otherSchedule]],
    );
    expect((await ingestMatch(match, otherSchedule, receipt.updated_at)).status).toBe(403);
    expect((await ingestMatch(match, schedule, receipt.updated_at)).status).toBe(200);
    expect((await pool.query("SELECT scheduled_match_id FROM matches WHERE id=$1", [match])).rows[0])
      .toEqual({ scheduled_match_id: schedule });
  });

  it("tombstones an assessment committed immediately before parent deletion", async () => {
    const match = await createMatch();
    const assessment = randomUUID();
    const { first, second } = await raceLockedWrites(
      () => saveAssessment(assessment, match, "held create"),
      () => deleteMatch(match),
    );
    expect([first.status, second.status]).toEqual([200, 204]);
    const receipt = await first.json() as { updated_at: string };
    const after = await readAssessment(assessment);
    expect(after.deleted_at).toBe(after.updated_at);
    expect(Date.parse(after.updated_at)).toBeGreaterThan(Date.parse(receipt.updated_at));
    expect((await (await app.request("/assessments")).json() as Array<{ id: string }>).map(x => x.id))
      .not.toContain(assessment);
  });

  it("rejects stale journal editors and permits an explicit re-add using the tombstone version", async () => {
    const match = await createMatch();
    const id = randomUUID();
    const created = await saveAssessment(id, match, "original");
    expect(created.status).toBe(200);
    const original = await created.json() as { updated_at: string };
    expect((await app.request(`/assessments/${id}`, { method: "DELETE" })).status).toBe(204);
    const deleted = await readAssessment(id);
    expect(deleted.deleted_at).toBe(deleted.updated_at);
    expect((await saveAssessment(id, match, "stale editor", original.updated_at)).status).toBe(409);
    expect((await saveAssessment(id, match, "legacy retry")).status).toBe(409);
    expect(await readAssessment(id)).toEqual(deleted);
    expect((await saveAssessment(id, match, "explicit re-add", deleted.updated_at)).status).toBe(200);
    expect(await readAssessment(id)).toMatchObject({ overall: "explicit re-add", deleted_at: null });
  });

  it("rejects an assessment edit whose parent deletion holds the row first", async () => {
    const match = await createMatch();
    const assessment = randomUUID();
    expect((await saveAssessment(assessment, match, "original")).status).toBe(200);
    expect((await deleteMatch(match, "foreign")).status).toBe(404);
    expect((await readAssessment(assessment)).deleted_at).toBeNull();
    const { first, second } = await raceLockedWrites(
      () => deleteMatch(match),
      () => saveAssessment(assessment, match, "late edit"),
    );
    expect([first.status, second.status]).toEqual([204, 404]);
    expect(await second.json()).toEqual({ error: "match_not_found" });
    expect((await saveAssessment(randomUUID(), match, "late create")).status).toBe(404);
    expect(await readAssessment(assessment)).toMatchObject({ overall: "original", deleted_at: expect.any(String) });
  });

  it("rejects a stale move after the former parent has tombstoned the assessment", async () => {
    const previousMatch = await createMatch();
    const targetMatch = await createMatch();
    const assessment = randomUUID();
    expect((await saveAssessment(assessment, previousMatch, "original")).status).toBe(200);
    const { first, second } = await raceLockedWrites(
      () => deleteMatch(previousMatch),
      () => saveAssessment(assessment, targetMatch, "stale move"),
    );
    expect([first.status, second.status]).toEqual([204, 409]);
    expect(await second.json()).toEqual({ error: "assessment_conflict" });
    expect(await readAssessment(assessment))
      .toMatchObject({ match_id: previousMatch, overall: "original", deleted_at: expect.any(String) });
  });
});

async function createMatch(): Promise<string> {
  const id = randomUUID();
  await pool.query(`
    INSERT INTO matches (id, owner_id, started_at, completed_at, home_team_name, away_team_name)
    VALUES ($1,$2,now(),now(),'Home','Away')
  `, [id, owner]);
  return id;
}

function saveAssessment(id: string, matchId: string, overall: string, base?: string) {
  return Promise.resolve(app.request("/assessments", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ id, match_id: matchId, overall, base_updated_at: base }),
  }));
}

function deleteMatch(id: string, actor = "owner") {
  return Promise.resolve(app.request(`/matches/${id}`, { method: "DELETE", headers: { "X-Local-Owner": actor } }));
}

function ingestMatch(id: string, scheduledMatchId: string | null, base?: string) {
  return Promise.resolve(app.request("/matches/ingest", {
    method: "POST",
    headers: { "Content-Type": "application/json", "Idempotency-Key": randomUUID() },
    body: JSON.stringify({
      base_updated_at: base,
      match: {
        id, scheduled_match_id: scheduledMatchId, completed_at: "2026-12-29T08:00:00Z",
        number_of_periods: 2, home_team_name: "Home", away_team_name: "Away",
        penalty_initial_rounds: 5, home_score: 1, away_score: 0,
      },
    }),
  }));
}

async function readAssessment(id: string) {
  const response = await app.request("/assessments?updatedAfter=1970-01-01T00:00:00Z");
  const rows = await response.json() as Array<{
    id: string; match_id: string; updated_at: string; deleted_at: string | null; overall: string;
  }>;
  const row = rows.find(item => item.id === id);
  if (!row) throw new Error("Expected assessment row in incremental result");
  return row;
}

async function raceLockedWrites(firstWrite: () => Promise<Response>, secondWrite: () => Promise<Response>) {
  const holder = await pool.connect();
  let first: Promise<Response> | undefined;
  let second: Promise<Response> | undefined;
  try {
    await holder.query("BEGIN");
    await holder.query("SELECT pg_advisory_xact_lock($1::bigint)", [testGate]);
    first = firstWrite();
    await waitForLock("advisory");
    second = secondWrite();
    await waitForLock("transactionid");
  } finally {
    await holder.query("ROLLBACK");
    holder.release();
  }
  return { first: await first!, second: await second! };
}

async function waitForLock(type: "advisory" | "transactionid") {
  const deadline = Date.now() + 5_000;
  do {
    const result = await pool.query<{ waiting: boolean }>(`
      SELECT EXISTS (
        SELECT FROM pg_locks AS lock JOIN pg_stat_activity AS activity ON lock.pid = activity.pid
        WHERE activity.datname = current_database() AND NOT lock.granted AND lock.locktype = $1
      ) AS waiting
    `, [type]);
    if (result.rows[0]?.waiting) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  } while (Date.now() < deadline);
  throw new Error(`Expected local PostgreSQL request to wait for a ${type} lock`);
}
