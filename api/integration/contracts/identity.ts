import { expect, it } from "vitest";
import type { Pool } from "pg";
import type { startFixture } from "../hosts/fixture";
import { alice, clientId, eventBody, signedRequest } from "../fixtures/workos";

type Fixture = Awaited<ReturnType<typeof startFixture>>;
const old = "2026-12-02T00:00:00.000Z";
const recent = "2026-12-04T00:00:00.000Z";
const hook = "/webhooks/workos";
const headers = (token: string) => ({ Authorization: `Bearer ${token}`, "Content-Type": "application/json" });

export function identityContracts(pool: Pool, current: () => Fixture) {
  const provision = (subject: string) => pool.query(
    "insert into app_users (workos_client_id,workos_user_id) values ($1,$2)", [clientId, subject]);

  it("pins the application and issuer, validates signed session lifetime and refuses non-invitees", async () => {
    const { authority, send } = current();
    const now = Math.floor(Date.now() / 1000);
    for (const claims of [{ client_id: "client_Wrong" }, { iss: "https://example.invalid" }, { exp: now - 10 }]) {
      const response = await send("/api/me", { headers: headers(await authority.token(alice, claims)) });
      expect(response.status).toBe(401);
      expect(response.headers.get("Cache-Control")).toBe("no-store");
    }
    const nonInvitee = "user_NeverAdmitted";
    const token = await authority.token(nonInvitee);
    const body = eventBody(nonInvitee, "user.created", "NoInvite", recent);
    const [event, session] = await Promise.all([
      send(hook, signedRequest(body)), send("/api/me", { headers: headers(token) }),
    ]);
    expect(event.status).toBe(200);
    expect(session.status).toBe(403);
    expect((await pool.query("select from app_users where workos_user_id=$1", [nonInvitee])).rowCount).toBe(0);
    expect((await pool.query("select from workos_events where subject=$1", [nonInvitee])).rowCount).toBe(0);
  });

  it("verifies signed original bytes before parsing and rejects tampering, drift and stale timestamps", async () => {
    const { send } = current();
    const body = eventBody(alice, "user.updated", "NoClaim", recent);
    const signed = signedRequest(body);
    const foreign = JSON.stringify({ ...JSON.parse(body), context: { client_id: "client_Wrong" } });
    for (const init of [
      { ...signed, body: body + " " }, signedRequest(body, Date.now() - 300000),
      signedRequest(body, Date.now() + 300000), signedRequest(body, Date.now(), "other-endpoint"),
    ]) {
      expect((await send(hook, init)).status).toBe(400);
    }
    expect((await send(hook, signedRequest("{"))).status).toBe(422);
    expect((await send(hook, signedRequest(foreign))).status).toBe(403);
    expect((await send(hook, signedRequest("a".repeat(262145)))).status).toBe(413);
    expect((await pool.query("select from workos_events where event_id='event_NoClaim'")).rowCount).toBe(0);
  });

  it("orders profile events, deduplicates retries and makes deletion win even before admission", async () => {
    const { authority, send } = current();
    const subject = "user_Lifecycle";
    await provision(subject);
    const token = await authority.token(subject);
    const me = () => send("/api/me", { headers: headers(token) });
    const emit = (body: string) => send(hook, signedRequest(body));
    const created = eventBody(subject, "user.created", "Created", old);
    const [login, first, second] = await Promise.all([me(), emit(created), emit(created)]);
    expect([login.status, first.status, second.status]).toEqual([200, 200, 200]);
    expect((await emit(created + " ")).status).toBe(409);
    for (const [id, at, name] of [["New", recent, "José"], ["Delayed", old, "Old"], ["Equal", recent, "Equal"]] as const) {
      expect((await emit(eventBody(subject, "user.updated", id, at, name))).status).toBe(200);
    }
    await expect((await me()).json()).resolves.toMatchObject({ displayName: "José", workosUserId: subject });
    expect((await pool.query("select from workos_events where subject=$1", [subject])).rowCount).toBe(4);
    await pool.query("update app_users set access_revoked_at=now() where workos_user_id=$1", [subject]);
    expect((await me()).status).toBe(403);
    const deleted = eventBody(subject, "user.deleted", "Deletion", old);
    expect((await emit(deleted)).status).toBe(200);
    expect((await emit(deleted)).status).toBe(200);
    expect((await emit(eventBody(subject, "user.updated", "Late", recent))).status).toBe(200);
    expect((await me()).status).toBe(403);
    const account = await pool.query("select email,display_name,deleted_at from app_users where workos_user_id=$1", [subject]);
    expect(account.rows).toEqual([{ email: null, display_name: null, deleted_at: new Date(old) }]);
    const unseen = "user_Unseen";
    expect((await emit(eventBody(unseen, "user.deleted", "First", old))).status).toBe(200);
    await expect(provision(unseen)).rejects.toThrow(/previously deleted/);
  });

  it("honors voluntary deletion, returns the first receipt after a lost response and stops access", async () => {
    const { send, authority } = current();
    const subject = "user_Leaving";
    await provision(subject);
    const auth = headers(await authority.token(subject));
    const me = await (await send("/api/me", { headers: auth })).json() as { appUserId: string };
    const submit = (appUserId: string, workosUserId = subject) => send("/api/me/deletion-request", {
      method: "POST", headers: auth, body: JSON.stringify({ appUserId, workosUserId }),
    });
    expect((await submit(me.appUserId, alice)).status).toBe(409);
    expect((await submit(crypto.randomUUID())).status).toBe(409);
    const pair = await Promise.all([submit(me.appUserId), submit(me.appUserId)]);
    expect(pair.map(r => r.status)).toEqual([202, 202]);
    const [first, second] = await Promise.all(pair.map(r => r.json()));
    expect(first).toEqual({ requestedAt: expect.any(String) });
    expect(second).toEqual(first);
    expect((await submit(me.appUserId)).status).toBe(202);
    const blocked = await send("/api/me", { headers: auth });
    expect(blocked.status).toBe(403);
    await expect(blocked.json()).resolves.toEqual({ error: "account_deletion_pending", ...first as object });
    expect((await send("/api/teams", { method: "POST", headers: auth, body: "{}" })).status).toBe(403);
    expect((await pool.query("select from account_deletion_requests where app_user_id=$1", [me.appUserId])).rowCount).toBe(1);
  });

  it.each(["revoked", "pending"] as const)(
    "stops a previously authorized write blocked behind an account that becomes %s",
    async (change) => {
      const { send, authority } = current();
      const subject = change === "revoked" ? "user_RacingRevoke" : "user_RacingRequest";
      await provision(subject);
      const auth = headers(await authority.token(subject));
      const id = crypto.randomUUID();
      const operator = await pool.connect();
      let write: Promise<Response> | undefined;
      try {
        await operator.query("begin");
        const locked = await operator.query("select id, pg_backend_pid() as pid from app_users where workos_user_id=$1 for update", [subject]);
        const owner = locked.rows[0].id;
        // The ordinary admission SELECT can see the committed active account.
        // The product transaction must wait before accepting a mutation.
        write = send("/api/competitions", {
          method: "POST", headers: auth, body: JSON.stringify({ id, name: "Must not commit" }),
        });
        await expect.poll(async () => (await pool.query(
          "select 1 from pg_stat_activity where datname=current_database() and $1=any(pg_blocking_pids(pid))",
          [locked.rows[0].pid],
        )).rowCount).toBe(1);
        if (change === "pending") {
          await operator.query("insert into account_deletion_requests (app_user_id) values ($1)", [owner]);
        } else {
          await operator.query("update app_users set access_revoked_at=now() where id=$1", [owner]);
        }
        await operator.query("commit");
        const result = await write;
        expect(result.status).toBe(403);
        await expect(result.json()).resolves.toMatchObject({
          error: change === "pending" ? "account_deletion_pending" : "account_disabled",
        });
        expect((await pool.query("select from competitions where id=$1", [id])).rowCount).toBe(0);
      } finally {
        await operator.query("rollback");
        operator.release();
        await write;
      }
    },
  );

  it("reads the candidate's match during the write stop, processes deletions, closes completely and resumes", async () => {
    const { start, session, send, authority } = current();
    const key = "fallback-match";
    const match = {
      id: crypto.randomUUID(), completed_at: recent, number_of_periods: 2, home_team_name: "A",
      away_team_name: "B", home_score: 2, away_score: 1, penalty_initial_rounds: 5,
    };
    const auth = headers(session("session-a"));
    const upload = {
      method: "POST", body: JSON.stringify({ match, base_updated_at: null }),
      headers: { ...auth, "Idempotency-Key": key },
    };
    const created = await send("/api/matches/ingest", upload);
    expect(created.status).toBe(200);
    const receipt = await created.json();
    const subject = "user_Withdrawn";
    await provision(subject);
    const revoked = headers(await authority.token(subject));
    const fallback = await start(false, true);
    try {
      const readiness = await fallback.send("/health/ready");
      expect(readiness.status).toBe(200);
      await expect(readiness.json()).resolves.toMatchObject({ status: "ready", access_mode: "read_only" });
      const history = await fallback.send("/api/matches", { headers: auth });
      expect(history.status).toBe(200);
      await expect(history.json()).resolves.toContainEqual(expect.objectContaining({
        match: expect.objectContaining({ id: match.id, home_score: 2 }),
      }));
      expect((await fallback.send("/api/matches/ingest", upload)).status).toBe(503);
      const pending = headers(await authority.token("user_Leaving"));
      expect((await fallback.send("/api/me", { headers: pending })).status).toBe(403);
      const deletion = eventBody(subject, "user.deleted", "Withdrawn", recent);
      expect((await fallback.send(hook, signedRequest(deletion))).status).toBe(200);
      expect((await fallback.send("/api/me", { headers: revoked })).status).toBe(403);
    } finally {
      await fallback.close();
    }

    const stop = await start(false, false);
    try {
      const readiness = await stop.send("/health/ready");
      expect(readiness.status).toBe(503);
      await expect(readiness.json()).resolves.toMatchObject({ status: "not_ready", access_mode: "closed" });
      expect((await stop.send("/api/me", { headers: auth })).status).toBe(503);
      expect((await stop.send("/api/teams", { method: "POST" })).status).toBe(503);
      const event = eventBody(alice, "user.deleted", "Stopped", recent);
      expect((await stop.send(hook, signedRequest(event))).status).toBe(503);
      expect((await pool.query("select from workos_events where event_id='event_Stopped'")).rowCount).toBe(0);
    } finally {
      await stop.close();
    }
    const recovered = await send("/api/matches/ingest", upload);
    expect(recovered.status).toBe(200);
    await expect(recovered.json()).resolves.toEqual(receipt);
    expect((await send("/api/me", { headers: revoked })).status).toBe(403);
  });

  it("fails closed after unexpected seal removal even when activation and role still match", async () => {
    const { session, send } = current();
    await pool.query("alter table mutation_ledger_epochs drop constraint mutation_ledger_epochs_capture_retired_check");
    try {
      expect((await send("/health/ready")).status).toBe(503);
      const denied = await send("/api/competitions", {
        method: "POST", headers: headers(session("session-a")),
        body: JSON.stringify({ id: crypto.randomUUID(), name: "Forbidden write" }),
      });
      expect(denied.status).toBe(503);
      expect(denied.headers.get("Retry-After")).toBe("300");
      await expect(denied.json()).resolves.toEqual({ error: "service_unavailable" });
      const deletion = eventBody(alice, "user.deleted", "Unsealed", old);
      expect((await send(hook, signedRequest(deletion))).status).toBe(503);
      expect((await pool.query("select from workos_events where event_id='event_Unsealed'")).rowCount).toBe(0);
    } finally {
      await pool.query(`alter table mutation_ledger_epochs add constraint mutation_ledger_epochs_capture_retired_check
        check (status not in ('preparing', 'open') and capture_enforced is false)`);
    }
    expect((await send("/health/ready")).status).toBe(200);
  });
}
