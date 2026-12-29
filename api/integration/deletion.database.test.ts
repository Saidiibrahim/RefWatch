import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { migrate } from "drizzle-orm/node-postgres/migrator";
import { Pool } from "pg";
import { expect, it } from "vitest";
import { createApp } from "../src/app";
import { createDatabase } from "../src/db/client";
import type { Runtime } from "../src/runtime/contracts";
import {
  alice, bob, clientId, eventBody, grants, issuer, role, signedRequest, syntheticIssuer, webhookSecret,
} from "./fixtures/workos";
import { localDatabaseURL } from "./localDatabase";

const sql = readFileSync(new URL("../operations/fulfill-deletion.sql", import.meta.url), "utf8");
const migrationsFolder = fileURLToPath(new URL("../src/db/migrations/", import.meta.url));
const marker = "refwatch:local:account-deletion";
const branch_id = "local-account-deletion";

it("fulfills an authenticated deletion request after signed WorkOS removal and preserves unrelated data", async () => {
  const suffix = randomUUID().replaceAll("-", "").slice(0, 16);
  const database_name = `deletion_${suffix}`;
  const runtimeRole = `deletion_runtime_${suffix}`;
  const url = new URL(localDatabaseURL);
  url.pathname = `/${database_name}`;
  const runtimeURL = new URL(url);
  runtimeURL.username = runtimeRole;
  const control = new Pool({ connectionString: localDatabaseURL });
  const operator = new Pool({ connectionString: url.href });
  const runtime = new Pool({ connectionString: runtimeURL.href });
  try {
    await control.query(`CREATE DATABASE "${database_name}"`);
    await control.query(`CREATE ROLE "${runtimeRole}" LOGIN`);
    const migrator = await operator.connect();
    try {
      await migrate(createDatabase(migrator), { migrationsFolder });
    } finally {
      migrator.release();
    }
    await operator.query(grants.replaceAll(role, runtimeRole));
    await operator.query(
      "insert into public.runtime_database_markers (marker, branch_id, environment) values ($1, $2, 'local')",
      [marker, branch_id],
    );
    await operator.query(
      "insert into public.workos_activation (client_id, issuer, environment) values ($1, $2, 'local')",
      [clientId, issuer],
    );
    const owner = await seedAccount(operator, alice, "Alice");
    const other = await seedAccount(operator, bob, "Bob");
    const before = await counts(operator);

    const authority = await syntheticIssuer();
    const app = createApp();
    const env: Runtime = {
      environment: "local", releaseId: "local-account-deletion", writesEnabled: true, lifecycleEnabled: true,
      workosClientId: clientId, workosIssuer: issuer, workosWebhookSecret: webhookSecret,
      fetch: async () => authority.jwks(),
      async withDb(work) {
        const connection = await runtime.connect();
        try { return await work(createDatabase(connection)); } finally { connection.release(); }
      },
    };
    const headers = { authorization: `Bearer ${await authority.token(alice)}`, "content-type": "application/json" };
    const request = await app.request("/api/me/deletion-request", {
      method: "POST", headers, body: JSON.stringify({ appUserId: owner.id, workosUserId: alice }),
    }, env);
    expect(request.status).toBe(202);
    expect((await app.request("/api/me", { headers }, env)).status).toBe(403);
    const readReceipt = async () => (await operator.query<{ requested_at: string; completed_at: string | null }>(
      "select requested_at::text, completed_at::text from public.account_deletion_requests where app_user_id = $1",
      [owner.id],
    )).rows[0]!;

    const target = {
      database_name, operator_role: "postgres", environment: "local", branch_id, marker, client_id: clientId, issuer,
      user_id: alice, app_user_id: owner.id, requested_at: (await readReceipt()).requested_at,
      deletion_event_id: "event_AccountDeletion",
    };
    const fulfill = (overrides = {}, pool = operator) => runDeletion(pool, { ...target, ...overrides });
    const deletion = eventBody(alice, "user.deleted", "AccountDeletion", new Date().toISOString());
    const forged = await app.request("/webhooks/workos", signedRequest(deletion, Date.now(), "invalid"), env);
    expect(forged.status).toBe(400);
    await expect(fulfill()).rejects.toThrow(/exact request, WorkOS deletion event and scrubbed identity/);
    expect((await readReceipt()).completed_at).toBeNull();
    expect(await counts(operator)).toEqual(before);
    expect((await app.request("/webhooks/workos", signedRequest(deletion), env)).status).toBe(200);
    expect(await operator.query(
      "select 1 from public.workos_events where client_id=$1 and subject=$2 and kind='user.deleted'", [clientId, alice],
    )).toMatchObject({ rowCount: 1 });
    await expect(fulfill({ operator_role: runtimeRole }, runtime)).rejects.toThrow(/audited operator session/);
    await expect(fulfill({ branch_id: "wrong-branch" })).rejects.toThrow(/marker and activation/);
    await expect(fulfill({ app_user_id: other.id })).rejects.toThrow(/exact request/);
    await expect(fulfill({ requested_at: "2000-01-01T00:00:00.000Z" })).rejects.toThrow(/exact request/);
    await expect(fulfill({ deletion_event_id: "event_WrongDelivery" })).rejects.toThrow(/exact request/);

    // A dangling reference would silently null out another account's match link.
    await operator.query("update public.matches set scheduled_match_id=$1 where id=$2", [owner.scheduled, other.match]);
    await expect(fulfill()).rejects.toThrow(/cross-account references/);
    expect((await operator.query<{ scheduled_match_id: string }>(
      "select scheduled_match_id from public.matches where id=$1", [other.match],
    )).rows[0]?.scheduled_match_id).toBe(owner.scheduled);
    await operator.query("update public.matches set scheduled_match_id=$1 where id=$2", [other.scheduled, other.match]);
    await operator.query("update public.ai_attachments set storage_key='test-object' where message_id=$1", [owner.message]);
    await expect(fulfill()).rejects.toThrow(/external object removal/);
    await operator.query("update public.ai_attachments set storage_key=null where message_id=$1", [owner.message]);
    await operator.query("create table public.deletion_drift (owner_id uuid references public.app_users(id))");
    await expect(fulfill()).rejects.toThrow(/unreviewed foreign key/);
    await operator.query("drop table public.deletion_drift");
    await operator.query("alter table public.match_events drop constraint match_events_match_id_matches_id_fk");
    await expect(fulfill()).rejects.toThrow(/unreviewed foreign key/);
    await operator.query(`alter table public.match_events add constraint match_events_match_id_matches_id_fk
      foreign key (match_id) references public.matches(id) on delete cascade`);
    await operator.query("insert into public.mutation_entity_revisions values ('matches', 'retained', 1)");
    await expect(fulfill()).rejects.toThrow(/retained identity or capture history/);
    await operator.query("delete from public.mutation_entity_revisions where entity_key='retained'");

    const writer = await operator.connect();
    try {
      await writer.query("begin");
      await writer.query("update public.matches set home_score=42 where id=$1", [owner.match]);
      await expect(fulfill()).rejects.toMatchObject({ code: "55P03" });
    } finally {
      await writer.query("rollback");
      writer.release();
    }
    expect(await counts(operator)).toEqual(before);
    expect((await readReceipt()).completed_at).toBeNull();

    const unrelated = await snapshot(operator, other);
    const references = await operator.query("select id from public.reference_teams order by id");
    await fulfill();
    const completed = await readReceipt();
    expect(completed.completed_at).toBeTruthy();
    expect(await counts(operator)).toEqual(Object.fromEntries(Object.keys(before).map(table => [table, 1])));
    expect(await snapshot(operator, other)).toEqual(unrelated);
    expect((await operator.query("select id from public.reference_teams order by id")).rows).toEqual(references.rows);
    const retainedIdentity = (await operator.query(
      "select id, workos_client_id, workos_user_id, deleted_at, email, raw_user_metadata from public.app_users where id=$1",
      [owner.id],
    )).rows[0];
    expect(retainedIdentity).toMatchObject({
      id: owner.id, workos_client_id: clientId, workos_user_id: alice, deleted_at: expect.any(Date),
      email: null, raw_user_metadata: null,
    });
    expect((await app.request("/api/me", { headers }, env)).status).toBe(403);
    await expect(operator.query("insert into public.app_users (workos_client_id, workos_user_id) values ($1,$2)",
      [clientId, alice])).rejects.toThrow(/previously deleted/);
    expect((await app.request("/webhooks/workos", signedRequest(deletion), env)).status).toBe(200);
    // Model an older restored record after reconciling the latest receipts and
    // tombstone. The same scoped cleanup must apply without changing completion.
    await operator.query("insert into public.user_devices (user_id,platform,model) values ($1,'iOS','restored')", [owner.id]);
    await fulfill();
    expect(await readReceipt()).toEqual(completed);
    expect(await counts(operator)).toEqual(Object.fromEntries(Object.keys(before).map(table => [table, 1])));
    expect(await snapshot(operator, other)).toEqual(unrelated);
  } finally {
    await Promise.all([operator.end(), runtime.end()]);
    try {
      await control.query(`DROP DATABASE IF EXISTS "${database_name}"`);
      await control.query(`DROP ROLE IF EXISTS "${runtimeRole}"`);
    } finally {
      await control.end();
    }
  }
});

async function runDeletion(pool: Pool, target: object) {
  const connection = await pool.connect();
  try {
    await connection.query("begin isolation level read committed");
    await connection.query("set local row_security = off");
    await connection.query("set local search_path = pg_catalog, public");
    await connection.query("select set_config('refwatch.deletion_target', $1, true)", [JSON.stringify(target)]);
    await connection.query(sql);
    await connection.query("commit");
  } catch (error) {
    await connection.query("rollback");
    throw error;
  } finally {
    connection.release();
  }
}

async function seedAccount(pool: Pool, subject: string, name: string) {
  const id = randomUUID();
  const team = randomUUID();
  const member = randomUUID();
  const competition = randomUUID();
  const venue = randomUUID();
  const scheduled = randomUUID();
  const match = randomUUID();
  const preset = randomUUID();
  const thread = randomUUID();
  const message = randomUUID();
  await pool.query(`insert into public.app_users (
    id, workos_client_id, workos_user_id, display_name, email, avatar_url, email_verified,
    workos_profile_updated_at, clerk_profile_updated_at, email_confirmed_at, last_sign_in_at,
    raw_app_metadata, raw_user_metadata, is_sso_user, is_anonymous, primary_provider, provider_list
  ) values ($1, $2, $3, $4, 'test@example.invalid', 'https://example.invalid/photo', true,
    now(), now(), now(), now(), '{"test":"legacy"}', '{"test":"profile"}', true, true, 'legacy', '{legacy}')`,
  [id, clientId, subject, name]);
  await pool.query("insert into public.teams (id, owner_id, name) values ($1,$2,$3)", [team, id, name]);
  await pool.query("insert into public.team_members (id, team_id, display_name) values ($1,$2,$3)", [member, team, name]);
  await pool.query("insert into public.team_officials (id, team_id, display_name, role) values ($1,$2,$3,'coach')",
    [randomUUID(), team, name]);
  await pool.query("insert into public.team_tags (team_id, value) values ($1,'pilot')", [team]);
  await pool.query("insert into public.competitions (id, owner_id, name) values ($1,$2,$3)", [competition, id, name]);
  await pool.query("insert into public.venues (id, owner_id, name) values ($1,$2,$3)", [venue, id, name]);
  await pool.query(`insert into public.scheduled_matches
    (id,owner_id,home_team_name,away_team_name,kickoff_at,competition_id,venue_id,home_team_id)
    values ($1,$2,$3,'Away',now(),$4,$5,$6)`, [scheduled, id, name, competition, venue, team]);
  await pool.query(`insert into public.matches
    (id,owner_id,home_team_name,away_team_name,started_at,completed_at,scheduled_match_id,competition_id,venue_id,home_team_id)
    values ($1,$2,$3,'Away',now(),now(),$4,$5,$6,$7)`, [match, id, name, scheduled, competition, venue, team]);
  await pool.query("insert into public.match_periods (id,match_id,index,regulation_seconds) values ($1,$2,0,2700)",
    [randomUUID(), match]);
  await pool.query(`insert into public.match_events
    (id,match_id,occurred_at,period_index,clock_seconds,match_time_label,event_type,team_id,team_member_id,sequence)
    values ($1,$2,now(),0,20,'0:20','goal',$3,$4,0)`, [randomUUID(), match, team, member]);
  await pool.query("insert into public.match_metrics (match_id,owner_id) values ($1,$2)", [match, id]);
  await pool.query("insert into public.match_assessments (id,match_id,owner_id,overall) values ($1,$2,$3,$4)",
    [randomUUID(), match, id, name]);
  await pool.query("insert into public.match_deletion_intents (owner_id,match_id) values ($1,$2)", [id, randomUUID()]);
  await pool.query("insert into public.pages (owner_id,match_id,page_type,title) values ($1,$2,'match_report',$3)",
    [id, match, name]);
  await pool.query("insert into public.workout_presets (id,created_by,title,kind) values ($1,$2,$3,'outdoorRun')",
    [preset, id, name]);
  await pool.query(`insert into public.workout_sessions (id,owner_id,preset_id,state,kind,title,started_at)
    values ($1,$2,$3,'ended','outdoorRun',$4,now())`, [randomUUID(), id, preset, name]);
  await pool.query("insert into public.user_devices (user_id,platform,model) values ($1,'iOS','test')", [id]);
  await pool.query("insert into public.idempotency_keys (owner_id,key,request_hash) values ($1,'test',repeat('a',64))", [id]);
  await pool.query("insert into public.ai_threads (id,owner_id,title) values ($1,$2,$3)", [thread, id, name]);
  await pool.query("insert into public.ai_messages (id,thread_id,role,content) values ($1,$2,'user','{}')", [message, thread]);
  await pool.query("insert into public.ai_attachments (id,message_id,kind) values ($1,$2,'image')", [randomUUID(), message]);
  await pool.query("insert into public.ai_usage_daily (owner_id,on_date,model) values ($1,current_date,'test')", [id]);
  return { id, scheduled, match, message, team, member };
}

async function counts(pool: Pool) {
  const tables = [
    "ai_attachments", "ai_messages", "ai_threads", "ai_usage_daily", "competitions", "idempotency_keys",
    "match_assessments", "match_deletion_intents", "match_events", "match_metrics", "match_periods", "matches",
    "pages", "scheduled_matches", "team_members", "team_officials", "team_tags", "teams", "user_devices",
    "venues", "workout_presets", "workout_sessions",
  ];
  return Object.fromEntries(await Promise.all(tables.map(async table => [
    table, (await pool.query<{ count: number }>(`select count(*)::int from public.${table}`)).rows[0]!.count,
  ])));
}

async function snapshot(pool: Pool, rows: Awaited<ReturnType<typeof seedAccount>>) {
  return (await pool.query(`
    select to_jsonb(u) as identity, to_jsonb(m) as match, to_jsonb(s) as fixture, to_jsonb(tm) as roster,
      to_jsonb(e) as event, to_jsonb(p) as report, to_jsonb(a) as attachment
    from public.app_users u join public.matches m on m.owner_id=u.id
    join public.scheduled_matches s on s.id=m.scheduled_match_id
    join public.team_members tm on tm.team_id=m.home_team_id
    join public.match_events e on e.match_id=m.id
    join public.pages p on p.match_id=m.id
    join public.ai_threads t on t.owner_id=u.id
    join public.ai_messages msg on msg.thread_id=t.id
    join public.ai_attachments a on a.message_id=msg.id
    where u.id=$1`, [rows.id])).rows;
}
