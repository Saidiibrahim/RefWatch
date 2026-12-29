import { randomUUID } from "node:crypto";
import { readdir, readFile } from "node:fs/promises";
import { Client } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { localDatabaseURL } from "./localDatabase";

const ledgerLock = "593105010451970337";
const sealConstraint = "mutation_ledger_epochs_capture_retired_check";
const migrations = new URL("../src/db/migrations/", import.meta.url);
const captureTriggerCount = 23;
const syntheticClerkInstance = "ins_ledger_local";
const syntheticProfile = "user_ledger_local";
const payloadHash = "a".repeat(64);
const schemaHash = "b".repeat(64);
const baselineDataHash = "c".repeat(64);

describe("retirement of PostgreSQL mutation capture", () => {
  const databaseName = `refwatch_ledger_seal_${randomUUID().replaceAll("-", "")}`;
  const admin = new Client({ connectionString: localDatabaseURL });
  const databaseURL = new URL(localDatabaseURL);
  databaseURL.pathname = `/${databaseName}`;
  const db = new Client({ connectionString: databaseURL.toString() });
  let databaseCreated = false;
  let dbConnected = false;
  let seal: string;
  let contract: string;

  beforeAll(async () => {
    [seal, contract] = await Promise.all([
      readFile(new URL("0020_seal_capture.sql", migrations), "utf8"),
      readFile(new URL("../operations/retire-capture.sql", import.meta.url), "utf8"),
    ]);
    await admin.connect();
    await admin.query(`CREATE DATABASE "${databaseName}"`);
    databaseCreated = true;
    await db.connect();
    dbConnected = true;
    const priorMigrations = (await readdir(migrations))
      .filter((name) => /^00(?:0\d|1[0-7])_.+\.sql$/.test(name)).sort();
    expect(priorMigrations).toHaveLength(18);
    for (const name of priorMigrations) {
      await db.query(await readFile(new URL(name, migrations), "utf8"));
    }
  });

  afterAll(async () => {
    try {
      if (dbConnected) await db.end();
      if (databaseCreated) await admin.query(`DROP DATABASE "${databaseName}"`);
    } finally {
      await admin.end();
    }
  });

  it.each([
    ["preparing", false],
    ["open", false],
    ["frozen", true],
  ])("refuses existing %s epochs with capture_enforced=%s", async (status, enforced) => {
    const epochId = randomUUID();
    await db.query("BEGIN");
    try {
      await createEpoch(db, epochId, status, enforced);
      await expect(db.query(seal)).rejects.toMatchObject({ code: "55000" });
    } finally {
      await db.query("ROLLBACK");
    }
    expect(await hasSeal(db)).toBe(false);
    expect(await countCaptureTriggers(db)).toBe(captureTriggerCount);
  });

  it("uses the existing ledger lock and leaves the catalog untouched while a writer holds it", async () => {
    const writer = new Client({ connectionString: databaseURL.toString() });
    await writer.connect();
    try {
      await writer.query("BEGIN");
      await writer.query("SELECT pg_advisory_xact_lock_shared($1::bigint)", [ledgerLock]);
      await expect(db.query(seal)).rejects.toMatchObject({ code: "55P03" });
      expect(await hasSeal(db)).toBe(false);
      expect(await countCaptureTriggers(db)).toBe(captureTriggerCount);
    } finally {
      await writer.end();
    }
  });

  it("prevents reactivation, preserves committed and archived records, and removes only capture", async () => {
    const epochId = randomUUID();
    const ownerId = randomUUID();
    const teamId = randomUUID();
    await expect(db.query(contract)).rejects.toMatchObject({ code: "55000" });
    await db.query("ROLLBACK");
    expect(await countCaptureTriggers(db)).toBe(captureTriggerCount);
    await createArchivedHistory(db, epochId, ownerId, teamId);

    await db.query(seal);
    expect(await hasSeal(db)).toBe(true);
    expect(await countCaptureTriggers(db)).toBe(captureTriggerCount);
    await expectCaptureDisabled(db);
    const dormantEpoch = randomUUID();
    await db.query("BEGIN");
    try {
      await createEpoch(db, dormantEpoch, "frozen", false);
      await expect(db.query("UPDATE mutation_ledger_epochs SET capture_enforced = true WHERE id = $1", [dormantEpoch]))
        .rejects.toMatchObject({ code: "23514", constraint: sealConstraint });
    } finally {
      await db.query("ROLLBACK");
    }

    await expect(db.query(contract)).rejects.toThrow(/outstanding deliveries/);
    await db.query("ROLLBACK");
    expect(await countCaptureTriggers(db)).toBe(captureTriggerCount);
    await db.query(`UPDATE mutation_outbox_deliveries
      SET state = 'delivered', delivered_at = now(), encrypted_envelope = 'fixture',
        encryption_key_id = 'test-key', encryption_nonce = 'test-nonce', content_digest = $1`,
    [payloadHash]);

    const missing = await db.query(`
      DELETE FROM mutation_outbox_deliveries
      WHERE event_id = (SELECT event_id FROM mutation_outbox_events ORDER BY event_sequence LIMIT 1)
      RETURNING to_jsonb(mutation_outbox_deliveries) AS delivery
    `);
    expect(missing.rowCount).toBe(1);
    await expect(db.query(contract)).rejects.toThrow(/outstanding deliveries/);
    await db.query("ROLLBACK");
    expect(await countCaptureTriggers(db)).toBe(captureTriggerCount);
    await db.query(`
      INSERT INTO mutation_outbox_deliveries
      SELECT * FROM jsonb_populate_record(NULL::mutation_outbox_deliveries, $1::jsonb)
    `, [missing.rows[0].delivery]);

    const history = await readRetainedHistory(db);
    expect(history).toMatchObject({ epoch_count: 1, event_count: 3, delivery_count: 3, revision_count: 3 });
    await expectProductTransaction(db, teamId);
    expect(await readRetainedHistory(db)).toEqual(history);

    // A dependency outside the reviewed trigger set must roll back every drop.
    await db.query("CREATE VIEW capture_dependency AS SELECT 1 AS id");
    await db.query("CREATE TRIGGER unexpected_capture INSTEAD OF INSERT ON capture_dependency FOR EACH ROW EXECUTE FUNCTION refwatch_capture_mutation()");
    await expect(db.query(contract)).rejects.toMatchObject({ code: "2BP01" });
    await db.query("ROLLBACK");
    expect(await countCaptureTriggers(db)).toBe(captureTriggerCount + 1);
    await db.query("DROP TRIGGER unexpected_capture ON capture_dependency");
    await db.query("DROP VIEW capture_dependency");

    await db.query(contract);
    expect(await hasSeal(db)).toBe(true);
    expect(await countCaptureTriggers(db)).toBe(0);
    expect((await db.query("SELECT to_regprocedure('public.refwatch_capture_mutation()') AS capture")).rows[0]?.capture).toBeNull();
    expect(await readRetainedHistory(db)).toEqual(history);
    await expectCaptureDisabled(db);
    await expectProductTransaction(db, teamId);
    expect(await readRetainedHistory(db)).toEqual(history);

    await expect(db.query("UPDATE clerk_webhook_delivery_receipts SET payload_hash = $1", [schemaHash]))
      .rejects.toThrow(/processed Clerk webhook delivery receipts are immutable/);
    await expect(db.query("UPDATE mutation_outbox_events SET request_id = 'updated'"))
      .rejects.toThrow(/mutation_outbox_events are immutable/);
    await expect(db.query("UPDATE mutation_outbox_deliveries SET encrypted_envelope = 'updated'"))
      .rejects.toThrow(/materialized mutation delivery envelope is immutable/);
    await expect(db.query("UPDATE mutation_ledger_epochs SET baseline_snapshot_id = 'updated'"))
      .rejects.toThrow(/opened mutation ledger epoch baseline is immutable/);
  });

  it("finds a validated seal in the forward-migrated local test database", async () => {
    expect(await hasSeal(admin)).toBe(true);
    expect(await countCaptureTriggers(admin)).toBe(captureTriggerCount);
  });
});

async function createEpoch(db: Client, id: string, status: string, enforced: boolean): Promise<void> {
  await db.query(`
    INSERT INTO mutation_ledger_epochs (
      id, status, capture_enforced, baseline_snapshot_id, baseline_schema_hash, baseline_data_hash
    ) VALUES ($1, $2, $3, 'ledger-seal-local-fixture', $4, $5)
  `, [id, status, enforced, schemaHash, baselineDataHash]);
}

async function createArchivedHistory(db: Client, epochId: string, ownerId: string, teamId: string): Promise<void> {
  await db.query("BEGIN");
  try {
    await db.query("SELECT pg_advisory_xact_lock($1::bigint)", [ledgerLock]);
    await createEpoch(db, epochId, "open", true);
    await db.query(`
      SELECT set_config('refwatch.mutation_group_id', $1, true),
        set_config('refwatch.source_kind', 'admin', true),
        set_config('refwatch.request_id', 'sealed-history-fixture', true),
        set_config('refwatch.worker_version_id', 'ledger-local', true)
    `, [randomUUID()]);
    await db.query("INSERT INTO app_users (id, clerk_user_id) VALUES ($1, $2)", [ownerId, syntheticProfile]);
    await db.query("INSERT INTO teams (id, owner_id, name) VALUES ($1, $2, 'Archived team')", [teamId, ownerId]);
    await db.query(`
      INSERT INTO clerk_webhook_delivery_receipts (clerk_instance_id, svix_id, event_type, clerk_user_id, payload_hash)
      VALUES ($1, 'msg_ledger_local', 'user.created', $2, $3)
    `, [syntheticClerkInstance, syntheticProfile, payloadHash]);
    await db.query(`UPDATE mutation_ledger_epochs SET status = 'frozen', frozen_at = now(),
      frozen_event_sequence = (SELECT max(event_sequence) FROM mutation_outbox_events)
      WHERE id = $1`, [epochId]);
    await db.query("UPDATE mutation_ledger_epochs SET status = 'archived', capture_enforced = false WHERE id = $1", [epochId]);
    await db.query("COMMIT");
  } catch (error) {
    await db.query("ROLLBACK");
    throw error;
  }
}

async function expectCaptureDisabled(db: Client): Promise<void> {
  for (const [status, enforced] of [["preparing", false], ["open", true], ["frozen", true]] as const) {
    await expect(createEpoch(db, randomUUID(), status, enforced))
      .rejects.toMatchObject({ code: "23514", constraint: sealConstraint });
  }
}

async function expectProductTransaction(db: Client, teamId: string): Promise<void> {
  await db.query("UPDATE teams SET name = 'Persisted edit' WHERE id = $1", [teamId]);
  await db.query("BEGIN");
  try {
    await db.query("UPDATE teams SET name = 'Uncommitted edit' WHERE id = $1", [teamId]);
    await expect(db.query("UPDATE teams SET name = null WHERE id = $1", [teamId]))
      .rejects.toMatchObject({ code: "23502" });
  } finally {
    await db.query("ROLLBACK");
  }
  expect((await db.query("SELECT name FROM teams WHERE id = $1", [teamId])).rows)
    .toEqual([{ name: "Persisted edit" }]);
}

async function hasSeal(db: Client): Promise<boolean> {
  const result = await db.query(`
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.mutation_ledger_epochs'::regclass
      AND conname = $1 AND contype = 'c' AND convalidated
  `, [sealConstraint]);
  return result.rowCount === 1;
}

async function countCaptureTriggers(db: Client): Promise<number> {
  const result = await db.query(`
    SELECT count(*)::int AS count FROM pg_trigger
    WHERE NOT tgisinternal AND tgfoid = to_regprocedure('public.refwatch_capture_mutation()')
  `);
  return result.rows[0].count;
}

async function readRetainedHistory(db: Client) {
  return (await db.query(`
    SELECT (SELECT count(*)::int FROM mutation_ledger_epochs) AS epoch_count,
      (SELECT count(*)::int FROM mutation_outbox_events) AS event_count,
      (SELECT count(*)::int FROM mutation_outbox_deliveries) AS delivery_count,
      (SELECT count(*)::int FROM mutation_entity_revisions) AS revision_count,
      (SELECT jsonb_agg(to_jsonb(epoch) ORDER BY id) FROM mutation_ledger_epochs epoch) AS epochs,
      (SELECT jsonb_agg(to_jsonb(event) ORDER BY event_sequence) FROM mutation_outbox_events event) AS events,
      (SELECT jsonb_agg(to_jsonb(delivery) ORDER BY event_id) FROM mutation_outbox_deliveries delivery) AS deliveries,
      (SELECT jsonb_agg(to_jsonb(revision) ORDER BY table_name, entity_key) FROM mutation_entity_revisions revision) AS revisions,
      (SELECT jsonb_agg(to_jsonb(receipt) ORDER BY clerk_instance_id, svix_id) FROM clerk_webhook_delivery_receipts receipt) AS receipts
  `)).rows[0];
}
