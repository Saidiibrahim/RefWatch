import { readFileSync } from "node:fs";
import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { localDatabaseURL } from "./localDatabase";
import { alice, clientId, grants, issuer, role } from "./fixtures/workos";
import { safeRuntimeRole } from "../src/db/privileges";

const admin = new Pool({ connectionString: localDatabaseURL });
const roleURL = new URL(localDatabaseURL);
roleURL.username = role;
const worker = new Pool({ connectionString: roleURL.href });
const activate = "insert into workos_activation (client_id, issuer, environment) values ($1,$2,'local')";
const provision = "insert into app_users (workos_client_id, workos_user_id) values ($1,$2)";
const activateTarget = readFileSync(new URL("../operations/activate-workos.sql", import.meta.url), "utf8");
const admitSubject = readFileSync(new URL("../operations/admit-subject.sql", import.meta.url), "utf8");

beforeAll(async () => {
  await admin.query(`create role ${role} login`);
  await admin.query(grants);
});
afterAll(async () => { await worker.end(); await admin.end(); });

describe("operator-only admission on the expanded schema", () => {
  it("refuses stale snapshots, legacy identities and records, and admission prior to activation", async () => {
    const session = await admin.connect();
    try {
      await session.query("begin isolation level repeatable read");
      await session.query("select 1 from app_users");
      await admin.query("insert into app_users (clerk_user_id) values ('user_Historical')");
      await expect(session.query(activate, [clientId, issuer])).rejects.toThrow(/read committed/);
      await session.query("rollback");
      await expect(admin.query(activate, [clientId, issuer])).rejects.toThrow(/greenfield/);
      await admin.query("delete from app_users where clerk_user_id = 'user_Historical'");
      await expect(admin.query(provision, [clientId, alice])).rejects.toThrow(/foreign key/);
      await admin.query(`insert into clerk_user_deletion_tombstones
        (clerk_instance_id,clerk_user_id,deleted_at) values ('ins_History','user_Historical',now())`);
      await expect(admin.query(activate, [clientId, issuer])).rejects.toThrow(/greenfield/);
      await admin.query("delete from clerk_user_deletion_tombstones where clerk_instance_id = 'ins_History'");
      await expect(admin.query(activate.replace("'local'", "'staging'"), [clientId, issuer]))
        .rejects.toThrow(/marker/);
    } finally {
      await session.query("rollback");
      session.release();
    }
  });

  it("binds operator activation and admission to the sole reviewed marker and exact WorkOS app", async () => {
    const session = await admin.connect();
    const target = ["reviewed-marker", "reviewed-branch", "staging", clientId, issuer];
    const drift = ["other-marker", "other-branch", "production", "client_Other", issuer + "Other"]
      .map((value, index) => target.with(index, value));
    const marker = "insert into runtime_database_markers (marker,branch_id,environment) values ($1,$2,$3)";
    try {
      await session.query("begin isolation level read committed");
      expect((await session.query(activateTarget, target)).rowCount).toBe(0);
      await session.query(marker, target.slice(0, 3));
      for (const different of drift.slice(0, 3)) {
        expect((await session.query(activateTarget, different)).rowCount).toBe(0);
      }
      await session.query("savepoint ambiguous");
      await session.query(marker, drift[0]!.slice(0, 3));
      expect((await session.query(activateTarget, target)).rowCount).toBe(0);
      await session.query("rollback to ambiguous");
      expect((await session.query(activateTarget, target)).rowCount).toBe(1);
      await session.query("savepoint extra_marker");
      await session.query(marker, drift[0]!.slice(0, 3));
      expect((await session.query(admitSubject, [...target, alice])).rowCount).toBe(0);
      await session.query("rollback to extra_marker");
      for (const different of drift) {
        expect((await session.query(admitSubject, [...different, alice])).rowCount).toBe(0);
      }
      await session.query("savepoint unsealed");
      await session.query("alter table mutation_ledger_epochs drop constraint mutation_ledger_epochs_capture_retired_check");
      expect((await session.query(admitSubject, [...target, alice])).rowCount).toBe(0);
      await session.query("rollback to unsealed");
      const admitted = await session.query(admitSubject, [...target, alice]);
      expect(admitted.rowCount).toBe(1);
      const id = admitted.rows[0].id;
      expect((await session.query("select email, email_verified from app_users where id=$1", [id])).rows)
        .toEqual([{ email: null, email_verified: null }]);
      await session.query("update app_users set access_revoked_at=now() where id=$1", [id]);
      await session.query("savepoint duplicate");
      await expect(session.query(admitSubject, [...target, alice])).rejects.toMatchObject({ code: "23505" });
      await session.query("rollback to duplicate");
      expect((await session.query("select id from app_users where access_revoked_at is not null")).rows).toEqual([{ id }]);
      await session.query(`insert into workos_events (client_id,event_id,subject,kind,payload_hash)
        values ($1,'event_BeforeInvite','user_Removed','user.deleted',repeat('b',64))`, [clientId]);
      await expect(session.query(admitSubject, [...target, "user_Removed"])).rejects.toThrow(/previously deleted/);
    } finally {
      await session.query("rollback");
      session.release();
    }
    await expect(worker.query(activateTarget, target)).rejects.toMatchObject({ code: "42501" });
    await expect(worker.query(admitSubject, [...target, alice])).rejects.toMatchObject({ code: "42501" });
  });

  it("refuses broad read/write roles, admission, marker changes and identity edits as the Worker", async () => {
    const allowed = async () => (await worker.query(`select (${safeRuntimeRole}) as permitted`)).rows[0].permitted;
    expect(await allowed()).toBe(true);
    for (const inherited of ["pg_read_all_data", "pg_write_all_data"]) {
      await admin.query(`grant ${inherited} to ${role}`);
      expect(await allowed()).toBe(false);
      await admin.query(`revoke ${inherited} from ${role}`);
    }
    for (const permission of [
      "update (client_id) on workos_activation",
      "insert (marker) on runtime_database_markers",
      "update (status) on mutation_ledger_epochs",
      "update (subject) on workos_events",
      "update (id) on app_users",
      "update (workos_user_id) on app_users",
      "insert (completed_at) on account_deletion_requests",
      "update (requested_at) on account_deletion_requests",
      "update (match_id) on match_deletion_intents",
      "delete on match_deletion_intents",
    ]) {
      await admin.query(`grant ${permission} to ${role}`);
      try {
        expect(await allowed(), permission).toBe(false);
      } finally {
        await admin.query(`revoke ${permission} from ${role}`);
      }
    }
    expect(await allowed()).toBe(true);
    await expect(worker.query(activate, [clientId, issuer])).rejects.toMatchObject({ code: "42501" });
    await admin.query(activate, [clientId, issuer]);
    await expect(worker.query(provision, [clientId, alice])).rejects.toMatchObject({ code: "42501" });
    await admin.query(provision, [clientId, alice]);
    for (const denied of [
      "select raw_user_metadata from app_users",
      "update workos_activation set environment='staging'",
      "update app_users set access_revoked_at = now()",
      "update app_users set workos_user_id = 'user_Different'",
      "update runtime_database_markers set branch_id='unreviewed'",
      "delete from workos_events", "truncate table workos_events",
      "alter table app_users disable trigger all",
      "alter table mutation_ledger_epochs drop constraint mutation_ledger_epochs_capture_retired_check",
    ]) {
      await expect(worker.query(denied)).rejects.toMatchObject({ code: "42501" });
    }
    await worker.query("update app_users set display_name='Pilot'");
  });

  it("prevents identity reassignment, accidental double admission and resurrection even for a writer", async () => {
    await expect(admin.query(provision, [clientId, alice])).rejects.toMatchObject({ code: "23505" });
    await expect(admin.query("insert into app_users (clerk_user_id) values ('user_Old')")).rejects.toThrow(/closed/);
    await expect(admin.query("update workos_activation set issuer = issuer")).rejects.toThrow(/immutable/);
    await expect(admin.query("update app_users set id = gen_random_uuid()")).rejects.toThrow(/immutable/);
    await expect(admin.query("update app_users set workos_user_id = 'user_Other'")).rejects.toThrow(/immutable/);
    await expect(admin.query("delete from app_users")).rejects.toThrow(/tombstoned/);
    await worker.query("update app_users set deleted_at=now()");
    await expect(worker.query("update app_users set deleted_at=null")).rejects.toThrow(/immutable/);
    await worker.query(`insert into workos_events (client_id,event_id,subject,kind,payload_hash)
      values ($1,'event_BeforeAdmission','user_NotYetAdmitted','user.deleted',repeat('a',64))`, [clientId]);
    await expect(admin.query(provision, [clientId, "user_NotYetAdmitted"])).rejects.toThrow(/previously deleted/);
    await expect(admin.query("delete from workos_events")).rejects.toThrow(/immutable/);
  });
});
