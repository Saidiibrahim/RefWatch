import { createHash, randomUUID } from "node:crypto";
import { copyFile, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { migrate } from "drizzle-orm/node-postgres/migrator";
import { Client } from "pg";
import { expect, it } from "vitest";
import { createDatabase } from "../src/db/client";
import { alice, clientId, issuer } from "./fixtures/workos";
import { localDatabaseURL } from "./localDatabase";

const migrationsFolder = fileURLToPath(new URL("../src/db/migrations/", import.meta.url));
const baseline = 17;
const baselineHistoryDigest = "4df5affeb9a55d1dd00437eb952f13f00afbb1f730bb368e3b2310d16edfa695";
const historicalApp = "ins_3GWFGUd1rI6hx5lWlUxMYAkxdac";
const historicalDigest = "27406b8d851d38a0e2bb79aa2176e45d2b085ba3c5e2c0b2a0e366cdaf0ddf18";
const activate = "insert into workos_activation (client_id, issuer, environment) values ($1, $2, $3)";

interface Journal {
  version: string;
  dialect: string;
  entries: { idx: number; version: string; when: number; tag: string; breakpoints: boolean }[];
}

const journal: Journal = JSON.parse(await readFile(join(migrationsFolder, "meta", "_journal.json"), "utf8"));

it("converges from the verified 0017 greenfield state and preserves its historical records", async () => {
  await withDatabases(2, async ([upgraded, fresh]) => {
    const start = performance.now();
    await migrateFromBaseline(upgraded!);
    const baselineHistory = await migrationHistory(upgraded!);
    expect(baselineHistory).toHaveLength(baseline + 1);
    const baselineFingerprint = baselineHistory.map(({ id, hash, created_at }) =>
      `${id}:${hash}:${created_at}`,
    ).join(",");
    expect(createHash("sha256").update(baselineFingerprint).digest("hex")).toBe(baselineHistoryDigest);
    const baselineCatalog = await catalog(upgraded!);
    expect(counts(baselineCatalog)).toMatchObject({ tables: 36, columns: 383, captureTriggers: 23 });
    await recordHistoricalActivation(upgraded!);
    const before = await historicalRows(upgraded!);
    expect(before).toMatchObject({
      receipt: expect.any(String), activation: expect.any(String), marker: expect.any(String),
      competitions: 5, teams: 54, users: 0,
    });

    const upgradeStart = performance.now();
    await migrate(createDatabase(upgraded!), { migrationsFolder });
    const upgradeMs = Math.round(performance.now() - upgradeStart);
    expect(await historicalRows(upgraded!)).toEqual(before);
    expect((await upgraded!.query("select 1 from workos_activation")).rowCount).toBe(0);

    await expect(upgraded!.query(activate, [clientId, issuer, "staging"])).rejects.toThrow(/database marker/);
    expect((await upgraded!.query(activate, [clientId, issuer, "production"])).rowCount).toBe(1);
    expect((await upgraded!.query(
      "insert into app_users (workos_client_id, workos_user_id) values ($1, $2) returning id, clerk_user_id",
      [clientId, alice],
    )).rows).toEqual([{ id: expect.stringMatching(/^[0-9a-f-]{36}$/), clerk_user_id: null }]);
    await expect(upgraded!.query("insert into app_users (clerk_user_id) values ('user_LateClerk')"))
      .rejects.toThrow(/identity admission is closed/);
    expect(await historicalRows(upgraded!)).toEqual({ ...before, users: 1 });

    const freshStart = performance.now();
    await migrate(createDatabase(fresh!), { migrationsFolder });
    const freshMs = Math.round(performance.now() - freshStart);
    const upgradedCatalog = await catalog(upgraded!);
    expect(upgradedCatalog).toEqual(await catalog(fresh!));
    const latestHistory = await migrationHistory(upgraded!);
    expect(latestHistory.slice(0, baselineHistory.length)).toEqual(baselineHistory);
    expect(latestHistory).toEqual(await migrationHistory(fresh!));
    expect(latestHistory).toEqual(await Promise.all(journal.entries.map(async (entry, index) => ({
      id: index + 1,
      hash: createHash("sha256").update(await readFile(join(migrationsFolder, entry.tag + ".sql"))).digest("hex"),
      created_at: String(entry.when),
    }))));
    expect((await upgraded!.query(`
      select convalidated from pg_constraint where conname = 'mutation_ledger_epochs_capture_retired_check'
    `)).rows).toEqual([{ convalidated: true }]);

    const repeatStart = performance.now();
    await migrate(createDatabase(upgraded!), { migrationsFolder });
    const repeatMs = Math.round(performance.now() - repeatStart);
    expect(await migrationHistory(upgraded!)).toEqual(latestHistory);
    expect(await catalog(upgraded!)).toEqual(upgradedCatalog);
    expect(await historicalRows(upgraded!)).toEqual({ ...before, users: 1 });
    console.info("Local migration comparison", {
      baseline: counts(baselineCatalog), latest: counts(upgradedCatalog),
      migrationRows: latestHistory.length, upgradeMs, freshMs, repeatMs,
      totalMs: Math.round(performance.now() - start),
    });
  });
});

it("keeps historical owners and existing event rows when WorkOS activation is refused", async () => {
  await withDatabases(1, async ([populated]) => {
    await migrateFromBaseline(populated!);
    await recordHistoricalActivation(populated!);
    const user = await populated!.query<{ id: string }>(
      "insert into app_users (clerk_user_id, email) values ('user_Historical', 'ref@example.invalid') returning id",
    );
    const owner = user.rows[0]!.id;
    await populated!.query(`
      insert into matches (id, owner_id, started_at, home_team_name, away_team_name)
      values (gen_random_uuid(), $1, now(), 'Home', 'Away')
    `, [owner]);
    await populated!.query(`
      insert into match_events (id, match_id, occurred_at, period_index, clock_seconds, match_time_label, event_type)
      select gen_random_uuid(), id, now(), 0, 15, '00:15', 'goal' from matches
    `);
    const before = await populated!.query(`
      select to_jsonb(a) as account, to_jsonb(m) as match, to_jsonb(e) as event
      from app_users a join matches m on m.owner_id = a.id join match_events e on e.match_id = m.id
    `);
    expect(before.rowCount).toBe(1);

    await migrate(createDatabase(populated!), { migrationsFolder });
    const after = await populated!.query(`
      select to_jsonb(a) - array['workos_client_id', 'workos_user_id', 'workos_profile_updated_at', 'access_revoked_at'] as account,
        to_jsonb(m) as match, to_jsonb(e) - 'sequence' as event,
        e.sequence, a.workos_user_id, a.workos_client_id
      from app_users a join matches m on m.owner_id = a.id join match_events e on e.match_id = m.id
    `);
    expect(after.rows).toEqual([{
      ...before.rows[0], sequence: null, workos_user_id: null, workos_client_id: null,
    }]);
    await expect(populated!.query(activate, [clientId, issuer, "production"])).rejects.toThrow(/greenfield identity registry/);
    expect((await populated!.query("select 1 from workos_activation")).rowCount).toBe(0);
    await expect(populated!.query(
      "insert into app_users (workos_client_id, workos_user_id) values ($1, $2)",
      [clientId, alice],
    )).rejects.toMatchObject({ code: "23503" });
  });
});

async function withDatabases(count: number, run: (clients: Client[]) => Promise<void>) {
  const admin = new Client({ connectionString: localDatabaseURL });
  const databases: { name: string; client: Client }[] = [];
  try {
    await admin.connect();
    for (let i = 0; i < count; i++) {
      const name = "upgrade_" + randomUUID().replaceAll("-", "");
      const url = new URL(localDatabaseURL);
      url.pathname = name;
      const client = new Client({ connectionString: url.href });
      await admin.query(`create database "${name}"`);
      databases.push({ name, client });
      await client.connect();
    }
    await run(databases.map(({ client }) => client));
  } finally {
    try {
      for (const { name, client } of databases.reverse()) {
        await client.end();
        await admin.query(`drop database "${name}"`);
      }
    } finally {
      await admin.end();
    }
  }
}

async function migrateFromBaseline(client: Client) {
  const folder = await mkdtemp(join(tmpdir(), "refwatch-upgrade-"));
  try {
    const entries = journal.entries.filter(({ idx }) => idx <= baseline);
    await mkdir(join(folder, "meta"));
    await Promise.all(entries.map(({ tag }) =>
      copyFile(join(migrationsFolder, tag + ".sql"), join(folder, tag + ".sql")),
    ));
    await writeFile(join(folder, "meta", "_journal.json"), JSON.stringify({ ...journal, entries }));
    await migrate(createDatabase(client), { migrationsFolder: folder });
  } finally {
    await rm(folder, { recursive: true, force: true });
  }
}

async function recordHistoricalActivation(client: Client) {
  // The pre-WorkOS greenfield fixture and production lineage accepted by 0016.
  await client.query(`
    insert into identity_reconciliation_receipts
      (receipt_digest, clerk_instance_id, reconciliation_profile, authorization_profile, authorization_digest,
       clerk_issuer, clerk_domain, snapshot_captured_at, legacy_mapping_count, excluded_auth_count, mapping_hash,
       status, reviewed_at)
    values ($1, $2, 'greenfield_zero_legacy_v1', 'refwatch.greenfield-authorization.v1',
      '17e08fcf1fc61580c15f8957fcba5fc2ceb339df8332d8a937e0aa201ef65b9b',
      'https://clerk.refwatch.ibby.ai', 'refwatch.ibby.ai', '2026-07-20T00:00:00Z', 0, 0,
      '4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945',
      'verified', '2026-07-20T00:00:00Z')
  `, [historicalDigest, historicalApp]);
  await client.query(`
    insert into identity_reconciliation_activations (receipt_digest, clerk_instance_id) values ($1, $2)
  `, [historicalDigest, historicalApp]);
  await client.query(`
    insert into runtime_database_markers (marker, branch_id, environment)
    values ('refwatch:production:upgrade-proof', 'upgrade-proof', 'production')
  `);
}

async function historicalRows(client: Client) {
  const [row] = (await client.query(`
    select
      (select encode(convert_to(to_jsonb(r)::text, 'UTF8'), 'hex') from identity_reconciliation_receipts r) as receipt,
      (select encode(convert_to(to_jsonb(a)::text, 'UTF8'), 'hex') from identity_reconciliation_activations a) as activation,
      (select encode(convert_to(to_jsonb(m)::text, 'UTF8'), 'hex') from runtime_database_markers m) as marker,
      (select count(*)::int from reference_competitions) as competitions,
      (select count(*)::int from reference_teams) as teams,
      (select to_jsonb(array_agg(to_jsonb(c) order by c.code)) from reference_competitions c) as competition_rows,
      (select to_jsonb(array_agg(to_jsonb(t) order by t.reference_key)) from reference_teams t) as team_rows,
      (select count(*)::int from app_users) as users
  `)).rows;
  return row!;
}

async function migrationHistory(client: Client) {
  return (await client.query<{ id: number; hash: string; created_at: string }>(
    "select id, hash, created_at::text from drizzle.__drizzle_migrations order by id",
  )).rows;
}

type Catalog = { kind: string; name: string; definition: string }[];

async function catalog(client: Client): Promise<Catalog> {
  return (await client.query<Catalog[number]>(`
    with tables as (
      select c.oid, c.relname::text as name, concat(c.relkind, c.relrowsecurity, c.relforcerowsecurity) as definition
      from pg_class c join pg_namespace n on c.relnamespace = n.oid
      where n.nspname = 'public' and c.relkind in ('r', 'p')
    )
    select 'tables' as kind, name, definition from tables
    union all
    select 'columns', table_name || '.' || column_name, row(ordinal_position, udt_name, is_nullable, column_default)::text
      from information_schema.columns where table_schema = 'public'
    union all
    select 'constraints', t.name || '.' || c.conname, concat(c.convalidated, ':', pg_get_constraintdef(c.oid))
      from pg_constraint c join tables t on c.conrelid = t.oid
    union all
    select 'indexes', tablename || '.' || indexname, indexdef from pg_indexes where schemaname = 'public'
    union all
    select 'triggers', t.name || '.' || g.tgname, concat(g.tgenabled, ':', pg_get_triggerdef(g.oid))
      from pg_trigger g join tables t on g.tgrelid = t.oid where not g.tgisinternal
    union all
    select 'triggerFunctions', p.oid::regprocedure::text, pg_get_functiondef(p.oid)
      from pg_proc p join pg_namespace n on p.pronamespace = n.oid
      where n.nspname = 'public' and p.prorettype = 'trigger'::regtype
    union all
    select 'enumLabels', n.nspname || '.' || t.typname || '.' || e.enumlabel, e.enumsortorder::text
      from pg_enum e join pg_type t on e.enumtypid = t.oid join pg_namespace n on t.typnamespace = n.oid
      where n.nspname = 'public'
    order by kind, name
  `)).rows;
}

function counts(objects: Catalog) {
  const result = Object.fromEntries(
    ["tables", "columns", "constraints", "indexes", "triggers", "triggerFunctions", "enumLabels"]
      .map(kind => [kind, objects.filter(object => object.kind === kind).length]),
  );
  return {
    ...result,
    captureTriggers: objects.filter(object => object.kind === "triggers" && object.name.endsWith("_mutation_capture")).length,
  };
}
