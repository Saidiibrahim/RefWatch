import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { expect, it } from "vitest";
import type { Pool } from "pg";
import { matchBundleInput } from "../../src/routes/matches";
import type { startFixture } from "../hosts/fixture";

const original = readFileSync(new URL("../fixtures/refwatch-scheduled-successor.json", import.meta.url), "utf8");
const source = matchBundleInput.parse(JSON.parse(original));
const id = source.match.id;
const schedule = source.match.scheduled_match_id!;
const initialKey = "successor-ios-create";
type Fixture = Awaited<ReturnType<typeof startFixture>>;

export function scheduledResultContracts(pool: Pool, current: () => Fixture) {
  const upload = (body: string, key: string) => current().send("/api/matches/ingest", {
    method: "POST", body,
    headers: {
      Authorization: `Bearer ${current().session("session-a")}`,
      "Content-Type": "application/json", "Idempotency-Key": key,
    },
  });
  const read = async (token = "session-a") => {
    const response = await current().send("/api/matches?updatedAfter=1970-01-01T00:00:00Z", {
      headers: { Authorization: `Bearer ${current().session(token)}` },
    });
    expect(response.status).toBe(200);
    type Row = {
      match: { id: string; owner_id: string; scheduled_match_id: string; updated_at: string; deleted_at: string | null; home_score: number };
      periods: { id: string; index: number }[];
      events: { id: string; event_type: string; sequence: number }[];
      metrics: { owner_id: string; total_goals: number };
    };
    return (await response.json() as Row[]).filter(row => row.match.id === id);
  };
  it("replays the exact scheduled iPhone upload and preserves event sequence, edit history and tombstones", async () => {
    const { session, send } = current();
    const headers = { Authorization: `Bearer ${session("session-a")}`, "Content-Type": "application/json" };
    const owner = (await (await send("/api/me", { headers })).json() as { appUserId: string }).appUserId;
    expect(source.base_updated_at).toBeNull();
    expect(schedule).toBe("0190f8f4-5914-7b6c-9d6a-469a29f94699");
    const missing = await upload(original, initialKey);
    expect(missing.status).toBe(403);
    await expect(missing.json()).resolves.toMatchObject({ error: "forbidden_reference", field: "scheduled_match_id" });
    expect((await pool.query("select from idempotency_keys where key=$1", [initialKey])).rowCount).toBe(0);
    const fixture = await send("/api/scheduled-matches", {
      headers, method: "POST",
      body: JSON.stringify({ id: schedule, home_team_name: "Home", away_team_name: "Away", kickoff_at: source.match.completed_at }),
    });
    expect(fixture.status).toBe(200);
    const pair = await Promise.all([upload(original, initialKey), upload(original, initialKey)]);
    expect(pair.map(r => r.status)).toEqual([200, 200]);
    const receipt = await pair[0]!.json() as { match_id: string; updated_at: string };
    await expect(pair[1]!.json()).resolves.toEqual(receipt);
    const history = await read();
    expect(history).toHaveLength(1);
    expect(await read("session-b")).toEqual([]);
    const saved = history[0]!;
    expect(saved.match).toMatchObject({ id, owner_id: owner, scheduled_match_id: schedule, updated_at: receipt.updated_at });
    expect(saved.metrics).toMatchObject({ owner_id: owner, total_goals: 1 });
    expect(saved.events.map(e => e.id)).toEqual(source.events.map(e => e.id));
    expect(saved.events.map(e => e.sequence)).toEqual([0, 1, 2, 3]);
    expect(saved.periods.map(p => p.id)).toEqual(source.periods.map(p => p.id));
    if (process.env.REFWATCH_CONTRACT_PROOF) {
      // Both hosts must produce the same entire DTO. Normalize only generated
      // timestamps and the server-assigned account ID after checking relations.
      writeFileSync(process.env.REFWATCH_CONTRACT_PROOF, JSON.stringify(saved, (key, value: unknown) => {
        if (value === owner) return "<owner>";
        if (["created_at", "updated_at", "generated_at"].includes(key) && typeof value === "string") {
          expect(Number.isFinite(Date.parse(value))).toBe(true);
          return "<time>";
        }
        return value;
      }, 2), { flag: "wx", mode: 0o600 });
    }
    const edited = { ...source, base_updated_at: receipt.updated_at, match: { ...source.match, home_score: 2 } };
    const stale = await upload(JSON.stringify(edited), initialKey);
    expect(stale.status).toBe(409);
    await expect(stale.json()).resolves.toEqual({ error: "idempotency_conflict" });

    // Force the database to reject a child *after* the parent and receipt
    // were written, irrespective of request validation and future DTO changes.
    await pool.query(`alter table match_events add constraint test_reject_child
      check (match_id <> '${id}'::uuid) not valid`);
    try {
      const failed = await upload(JSON.stringify(edited), "edit-after-failure");
      expect(failed.status).toBe(500);
      expect((await pool.query("select from idempotency_keys where key='edit-after-failure'")).rowCount).toBe(0);
      expect(await read()).toEqual(history);
    } finally {
      await pool.query("alter table match_events drop constraint test_reject_child");
    }
    const edit = await upload(JSON.stringify(edited), "edit-after-failure");
    expect(edit.status).toBe(200);
    const staleEdit = await upload(JSON.stringify(edited), "another-edit");
    expect(staleEdit.status).toBe(409);
    await expect(staleEdit.json()).resolves.toEqual({ error: "match_version_conflict" });
    expect((await send(`/api/scheduled-matches/${schedule}`, { method: "DELETE", headers })).status).toBe(204);
    await pool.query("update idempotency_keys set expires_at = now() - interval '24 hours' where key=$1", [initialKey]);
    await expect((await upload(original, initialKey)).json()).resolves.toEqual(receipt);
    expect((await read())[0]?.match.home_score).toBe(2);
    expect((await send(`/api/matches/${id}`, { method: "DELETE", headers })).status).toBe(204);
    await expect((await upload(original, initialKey)).json()).resolves.toEqual(receipt);
    const replay = await upload(original, "stale-create");
    expect(replay.status).toBe(409);
    await expect(replay.json()).resolves.toEqual({ error: "match_deleted" });
    expect((await read())[0]?.match.deleted_at).toBeTruthy();
    // An existing v1 receipt must remain readable by the original payload.
    const v1 = createHash("sha256").update(JSON.stringify(JSON.parse(original))).digest("hex");
    await pool.query("update idempotency_keys set request_hash=$1 where key=$2", [v1, initialKey]);
    await expect((await upload(original, initialKey)).json()).resolves.toEqual(receipt);
  });
}
