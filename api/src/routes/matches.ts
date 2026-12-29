import { accountWrite } from "./accountWrite";
import { readSyncJson } from "../utils/boundedJson";
import { and, eq, gte, inArray, isNull, sql } from "drizzle-orm";
import { Hono } from "hono";
import { z } from "zod";
import { competitions, idempotencyKeys, matchAssessments, matchDeletionIntents, matchEvents, matchMetrics, matchPeriods, matches, scheduledMatches, teamMembers, teams, venues } from "../db/schema";
import type { Env, Variables } from "../types";
import { parseISODate } from "../utils/dates";
import { snakeCaseJSON } from "../utils/json";
import { lockAndVersionEntity } from "../services/entityMutationVersion";

const uuid = z.uuid().transform((value) => value.toLowerCase());
const matchInput = z.object({
  id: uuid, owner_id: z.string().optional(), scheduled_match_id: uuid.nullable().optional(), status: z.string().default("completed"),
  started_at: z.iso.datetime().nullable().optional(), completed_at: z.iso.datetime(), duration_seconds: z.number().int().nullable().optional(),
  number_of_periods: z.number().int().positive(), regulation_minutes: z.number().int().nullable().optional(), half_time_minutes: z.number().int().nullable().optional(),
  competition_id: uuid.nullable().optional(), competition_name: z.string().nullable().optional(), venue_id: uuid.nullable().optional(), venue_name: z.string().nullable().optional(),
  home_team_id: uuid.nullable().optional(), home_team_name: z.string().min(1), away_team_id: uuid.nullable().optional(), away_team_name: z.string().min(1),
  extra_time_enabled: z.boolean().default(false), extra_time_half_minutes: z.number().int().nullable().optional(), penalties_enabled: z.boolean().default(false),
  penalty_initial_rounds: z.number().int().nonnegative(), home_score: z.number().int().nonnegative(), away_score: z.number().int().nonnegative(),
  final_score: z.unknown().nullable().optional(), source_device_id: z.string().nullable().optional(),
});
const periodInput = z.object({ id: uuid, match_id: uuid, index: z.number().int().nonnegative(), regulation_seconds: z.number().int().nonnegative(), added_time_seconds: z.number().int().nonnegative().default(0), result: z.unknown().nullable().optional() });
const eventInput = z.object({ id: uuid, match_id: uuid, occurred_at: z.iso.datetime(), period_index: z.number().int().nonnegative(), clock_seconds: z.number().int().nonnegative(), match_time_label: z.string().min(1), event_type: z.string().min(1), payload: z.unknown().nullable().optional(), team_side: z.string().nullable().optional(), team_id: uuid.nullable().optional(), team_member_id: uuid.nullable().optional() });
const metricsInput = z.object({ match_id: uuid, owner_id: z.string().optional(), regulation_minutes: z.number().int().nullable().optional(), half_time_minutes: z.number().int().nullable().optional(), extra_time_minutes: z.number().int().nullable().optional(), penalties_enabled: z.boolean().default(false), total_goals: z.number().int().default(0), total_cards: z.number().int().default(0), total_penalties: z.number().int().default(0), yellow_cards: z.number().int().default(0), red_cards: z.number().int().default(0), home_cards: z.number().int().default(0), away_cards: z.number().int().default(0), home_substitutions: z.number().int().default(0), away_substitutions: z.number().int().default(0), penalties_scored: z.number().int().default(0), penalties_missed: z.number().int().default(0), avg_added_time_seconds: z.number().int().default(0) });
export const matchBundleInput = z.object({
  match: matchInput,
  periods: z.array(periodInput).max(20).default([]),
  events: z.array(eventInput).max(500).default([]),
  metrics: metricsInput.nullable().optional(),
  base_updated_at: z.iso.datetime().nullable().optional(),
});
type MatchBundle = z.infer<typeof matchBundleInput>;
type MatchReceipt = { match_id: string; updated_at: string };
type ReadDatabase = Pick<Variables["db"], "select">;
type MatchReferences = Pick<typeof matches.$inferSelect,
  "scheduledMatchId" | "homeTeamId" | "awayTeamId" | "competitionId" | "venueId">;
type EventReferences = Pick<typeof matchEvents.$inferSelect, "id" | "teamId" | "teamMemberId">;

export const matchRoutes = new Hono<{ Bindings: Env; Variables: Variables }>();

matchRoutes.get("/", async (c) => {
  const ownerId = c.get("auth").appUserId; let after: Date | undefined;
  try { after = parseISODate(c.req.query("updatedAfter")); } catch { return c.json({ error: "invalid_updated_after" }, 422); }
  const filters = [eq(matches.ownerId, ownerId)];
  if (after) filters.push(gte(matches.updatedAt, after)); else filters.push(isNull(matches.deletedAt));
  // Read each match and its children from one snapshot, even during a concurrent edit.
  const bundles = await c.get("db").transaction(async (tx) => {
    const rows = await tx.select().from(matches).where(and(...filters)).orderBy(matches.updatedAt, matches.id);
    if (!rows.length) return [];
    const ids = rows.map((x) => x.id);
    const periods = await tx.select().from(matchPeriods).where(inArray(matchPeriods.matchId, ids))
      .orderBy(matchPeriods.matchId, matchPeriods.index);
    const events = await tx.select().from(matchEvents).where(inArray(matchEvents.matchId, ids))
      .orderBy(matchEvents.matchId, matchEvents.sequence, matchEvents.occurredAt, matchEvents.id);
    const metrics = await tx.select().from(matchMetrics).where(and(
      inArray(matchMetrics.matchId, ids), eq(matchMetrics.ownerId, ownerId),
    ));
    const periodsByMatch = Map.groupBy(periods, (row) => row.matchId);
    const eventsByMatch = Map.groupBy(events, (row) => row.matchId);
    const metricsByMatch = new Map(metrics.map((row) => [row.matchId, row]));
    return rows.map((match) => ({
      match,
      periods: periodsByMatch.get(match.id) ?? [],
      events: eventsByMatch.get(match.id) ?? [],
      metrics: metricsByMatch.get(match.id) ?? null,
    }));
  }, { isolationLevel: "repeatable read", accessMode: "read only" });
  return c.json(snakeCaseJSON(bundles));
});

matchRoutes.post("/ingest", async (c) => {
  const raw = await readSyncJson(c.req.raw); const parsed = matchBundleInput.safeParse(raw);
  if (!parsed.success) return c.json({ error: "validation_error", details: parsed.error.flatten() }, 422);
  const bundle = parsed.data; const matchId = bundle.match.id; const ownerId = c.get("auth").appUserId;
  if (bundle.periods.some((x) => x.match_id !== matchId)) return c.json({ error: "invalid_period_match" }, 422);
  if (bundle.events.some((x) => x.match_id !== matchId)) return c.json({ error: "invalid_event_match" }, 422);
  if (bundle.metrics && bundle.metrics.match_id !== matchId) return c.json({ error: "invalid_metrics_match" }, 422);

  const key = c.req.header("Idempotency-Key")?.trim();
  if (key && key.length > 200) return c.json({ error: "invalid_idempotency_key" }, 422);
  if (!key && bundle.base_updated_at !== undefined) return c.json({ error: "idempotency_key_required" }, 422);
  const requestHash = key ? await matchRequestHash(bundle) : undefined;

  const result = await accountWrite(c, async (tx) => {
    const version = await lockAndVersionEntity(tx, "match", matchId, async (id) => {
      const [persisted] = await tx.select({
        ownerId: matches.ownerId,
        updatedAt: matches.updatedAt,
        deletedAt: matches.deletedAt,
        scheduledMatchId: matches.scheduledMatchId,
        homeTeamId: matches.homeTeamId,
        awayTeamId: matches.awayTeamId,
        competitionId: matches.competitionId,
        venueId: matches.venueId,
      }).from(matches).where(eq(matches.id, id)).limit(1);
      return persisted;
    });
    if (version.existing && version.existing.ownerId !== ownerId) {
      return { kind: "forbidden" as const };
    }
    if (key && requestHash) {
      const cached = await readMatchReceipt(tx, ownerId, key);
      if (cached) return replayMatchReceipt(cached, requestHash, raw);
    }
    // Successful receipts stay replayable after later edits, schedule removal,
    // or deletion. A new operation requires the current version of a live row.
    if (version.existing?.deletedAt) return { kind: "deleted" as const };
    if (!version.existing) {
      const [deleted] = await tx.select({ matchId: matchDeletionIntents.matchId }).from(matchDeletionIntents)
        .where(and(eq(matchDeletionIntents.ownerId, ownerId), eq(matchDeletionIntents.matchId, matchId)))
        .limit(1);
      if (deleted) return { kind: "deleted" as const };
    }
    const baseVersion = bundle.base_updated_at == null ? null : new Date(bundle.base_updated_at).getTime();
    if (baseVersion !== (version.existing?.updatedAt.getTime() ?? null)) {
      return { kind: "stale" as const };
    }
    const invalidMatchReference = await findForeignReference(tx, ownerId, bundle.match, version.existing);
    if (invalidMatchReference) return { kind: "invalid_reference" as const, field: invalidMatchReference };
    const referencedEvents = bundle.events.filter((event) => event.team_id || event.team_member_id);
    const previousEvents = version.existing && referencedEvents.length
      ? await tx.select({ id: matchEvents.id, teamId: matchEvents.teamId, teamMemberId: matchEvents.teamMemberId })
        .from(matchEvents).where(and(
          eq(matchEvents.matchId, matchId),
          inArray(matchEvents.id, referencedEvents.map((event) => event.id)),
        ))
      : [];
    const invalidReference = await findInvalidEventReference(tx, ownerId, bundle.match, bundle.events, previousEvents);
    if (invalidReference) return { kind: "invalid_reference" as const, field: invalidReference };

    if (key && requestHash) {
      const claimed = await tx.insert(idempotencyKeys).values({
        ownerId, key, requestHash, responseBody: null, statusCode: 0,
      }).onConflictDoNothing().returning({ key: idempotencyKeys.key });
      if (!claimed.length) {
        // A different match ID can hold a different entity lock and claim the same owner/key.
        return replayMatchReceipt(await readMatchReceipt(tx, ownerId, key), requestHash, raw);
      }
    }
    const m = bundle.match; const updatedAt = version.updatedAt;
    const values = {
      id: version.id, ownerId, scheduledMatchId: m.scheduled_match_id ?? null, status: m.status,
      startedAt: new Date(m.started_at ?? m.completed_at), completedAt: new Date(m.completed_at), durationSeconds: m.duration_seconds ?? null,
      numberOfPeriods: m.number_of_periods, regulationMinutes: m.regulation_minutes ?? null, halfTimeMinutes: m.half_time_minutes ?? null,
      competitionId: m.competition_id ?? null, competitionName: m.competition_name ?? null, venueId: m.venue_id ?? null, venueName: m.venue_name ?? null,
      homeTeamId: m.home_team_id ?? null, homeTeamName: m.home_team_name, awayTeamId: m.away_team_id ?? null, awayTeamName: m.away_team_name,
      extraTimeEnabled: m.extra_time_enabled, extraTimeHalfMinutes: m.extra_time_half_minutes ?? null, penaltiesEnabled: m.penalties_enabled,
      penaltyInitialRounds: m.penalty_initial_rounds, homeScore: m.home_score, awayScore: m.away_score, finalScore: m.final_score ?? null,
      sourceDeviceId: m.source_device_id ?? null, deletedAt: null, updatedAt,
    };
    const { id: _id, ownerId: _ownerId, ...updateValues } = values;
    const saved = version.existing
      ? await tx.update(matches).set(updateValues).where(and(
        eq(matches.id, matchId), eq(matches.ownerId, ownerId), isNull(matches.deletedAt),
        // Node and the HTTP receipt represent the version at millisecond precision.
        eq(sql<Date>`date_trunc('milliseconds', ${matches.updatedAt})`, version.existing.updatedAt),
      )).returning({ id: matches.id })
      : await tx.insert(matches).values(values).onConflictDoNothing().returning({ id: matches.id });
    // Every application writer uses the match lock. Roll back the receipt if
    // another database writer ignores the lock and changes this row.
    if (!saved.length) throw new Error("Match changed while its application lock was held");
    await tx.delete(matchPeriods).where(eq(matchPeriods.matchId, matchId)); await tx.delete(matchEvents).where(eq(matchEvents.matchId, matchId)); await tx.delete(matchMetrics).where(and(eq(matchMetrics.matchId, matchId), eq(matchMetrics.ownerId, ownerId)));
    if (bundle.periods.length) await tx.insert(matchPeriods).values(bundle.periods.map((x) => ({ id: x.id, matchId, index: x.index, regulationSeconds: x.regulation_seconds, addedTimeSeconds: x.added_time_seconds, result: x.result ?? null })));
    if (bundle.events.length) await tx.insert(matchEvents).values(bundle.events.map((x, sequence) => ({ id: x.id, matchId, sequence, occurredAt: new Date(x.occurred_at), periodIndex: x.period_index, clockSeconds: x.clock_seconds, matchTimeLabel: x.match_time_label, eventType: x.event_type, payload: x.payload ?? null, teamSide: x.team_side ?? null, teamId: x.team_id ?? null, teamMemberId: x.team_member_id ?? null })));
    if (bundle.metrics) { const x = bundle.metrics; await tx.insert(matchMetrics).values({ matchId, ownerId, regulationMinutes: x.regulation_minutes ?? null, halfTimeMinutes: x.half_time_minutes ?? null, extraTimeMinutes: x.extra_time_minutes ?? null, penaltiesEnabled: x.penalties_enabled, totalGoals: x.total_goals, totalCards: x.total_cards, totalPenalties: x.total_penalties, yellowCards: x.yellow_cards, redCards: x.red_cards, homeCards: x.home_cards, awayCards: x.away_cards, homeSubstitutions: x.home_substitutions, awaySubstitutions: x.away_substitutions, penaltiesScored: x.penalties_scored, penaltiesMissed: x.penalties_missed, avgAddedTimeSeconds: x.avg_added_time_seconds, generatedAt: updatedAt }); }
    const body = { match_id: matchId, updated_at: updatedAt.toISOString() };
    if (key && requestHash) await tx.update(idempotencyKeys).set({ responseBody: body, statusCode: 200 }).where(and(
      eq(idempotencyKeys.ownerId, ownerId), eq(idempotencyKeys.key, key), eq(idempotencyKeys.requestHash, requestHash),
    ));
    return { kind: "created" as const, body };
  });
  if (result.kind === "conflict") return c.json({ error: "idempotency_conflict" }, 409);
  if (result.kind === "pending") return c.json({ error: "idempotency_in_progress" }, 409);
  if (result.kind === "forbidden") return c.json({ error: "forbidden" }, 403);
  if (result.kind === "deleted") return c.json({ error: "match_deleted" }, 409);
  if (result.kind === "stale") return c.json({ error: "match_version_conflict" }, 409);
  if (result.kind === "invalid_reference") return c.json({ error: "forbidden_reference", field: result.field }, 403);
  return c.json(result.body);
});

matchRoutes.delete("/:id", async (c) => {
  const id = uuid.safeParse(c.req.param("id")); if (!id.success) return c.json({ error: "invalid_id" }, 422);
  const ownerId = c.get("auth").appUserId;
  const result = await accountWrite(c, async (tx) => {
    const version = await lockAndVersionEntity(tx, "match", id.data, async (normalizedId) => {
      const [existing] = await tx.select({
        ownerId: matches.ownerId,
        updatedAt: matches.updatedAt,
        deletedAt: matches.deletedAt,
      }).from(matches).where(eq(matches.id, normalizedId)).limit(1);
      return existing;
    });
    if (!version.existing) {
      // A timed-out first ingest can arrive after DELETE. Make it lose for this
      // owner even when the match has not reached the database yet.
      await tx.insert(matchDeletionIntents).values({ ownerId, matchId: version.id }).onConflictDoNothing();
      return [];
    }
    if (version.existing.ownerId !== ownerId || version.existing.deletedAt) return [];
    const removed = await tx.update(matches).set({
      deletedAt: version.updatedAt,
      updatedAt: version.updatedAt,
    }).where(and(
      eq(matches.id, version.id),
      eq(matches.ownerId, ownerId),
      isNull(matches.deletedAt),
    )).returning({ id: matches.id });
    if (!removed.length) return removed;

    // Assessment writers lock the live parent row before writing. Once the
    // parent update is locked, this cascade cannot miss a concurrent assessment.
    const childVersion = sql<Date>`greatest(
      ${version.updatedAt.toISOString()}::timestamptz,
      date_trunc('milliseconds', ${matchAssessments.updatedAt}) + interval '1 millisecond'
    )`;
    await tx.update(matchAssessments).set({ deletedAt: childVersion, updatedAt: childVersion }).where(and(
      eq(matchAssessments.matchId, version.id),
      eq(matchAssessments.ownerId, version.existing.ownerId),
      isNull(matchAssessments.deletedAt),
    ));
    return removed;
  });
  return result.length ? c.body(null, 204) : c.json({ error: "not_found" }, 404);
});

async function readMatchReceipt(db: ReadDatabase, ownerId: string, key: string) {
  const [receipt] = await db.select({
    requestHash: idempotencyKeys.requestHash,
    statusCode: idempotencyKeys.statusCode,
    responseBody: idempotencyKeys.responseBody,
  }).from(idempotencyKeys).where(and(
    eq(idempotencyKeys.ownerId, ownerId), eq(idempotencyKeys.key, key),
  )).limit(1);
  return receipt;
}

async function replayMatchReceipt(
  receipt: Awaited<ReturnType<typeof readMatchReceipt>>,
  requestHash: string,
  raw: unknown,
) {
  if (!receipt) return { kind: "conflict" as const };
  const hash = receipt.requestHash.startsWith("v2:") ? requestHash : await hashJSON(JSON.stringify(raw));
  if (receipt.requestHash !== hash) return { kind: "conflict" as const };
  if (receipt.statusCode === 200 && receipt.responseBody) {
    return { kind: "cached" as const, body: receipt.responseBody as MatchReceipt };
  }
  return { kind: "pending" as const };
}

async function matchRequestHash(bundle: MatchBundle): Promise<string> {
  const { owner_id: _owner, ...match } = bundle.match;
  const { owner_id: _metricsOwner, ...metrics } = bundle.metrics ?? {};
  const periods = [...bundle.periods].sort((a, b) => a.index - b.index)
    .map(({ id: _surrogate, ...period }) => omitNullValues(period));
  const representation = {
    match: omitNullValues(match),
    periods,
    events: bundle.events.map(omitNullValues),
    metrics: bundle.metrics ? omitNullValues(metrics) : null,
    base_updated_at: bundle.base_updated_at ?? null,
  };
  // Nested event/score documents are opaque. Preserve all their fields and array order.
  const json = JSON.stringify(representation, (_key, value: unknown) => {
    if (value === null || typeof value !== "object" || Array.isArray(value)) return value;
    return Object.fromEntries(Object.entries(value).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0));
  });
  return `v2:${await hashJSON(json)}`;
}

function omitNullValues(row: object) {
  return Object.fromEntries(Object.entries(row).filter(([, value]) => value !== null));
}

async function hashJSON(json: string): Promise<string> {
  const data = new TextEncoder().encode(json);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(digest)].map((x) => x.toString(16).padStart(2, "0")).join("");
}

async function findForeignReference(
  db: ReadDatabase,
  ownerId: string,
  match: z.infer<typeof matchInput>,
  previous: MatchReferences | undefined,
): Promise<string | null> {
  type RefTable = typeof scheduledMatches | typeof teams | typeof competitions | typeof venues;
  const checks: Array<[string, string | null | undefined, RefTable, string | null | undefined]> = [
    ["scheduled_match_id", match.scheduled_match_id, scheduledMatches, previous?.scheduledMatchId],
    ["home_team_id", match.home_team_id, teams, previous?.homeTeamId],
    ["away_team_id", match.away_team_id, teams, previous?.awayTeamId],
    ["competition_id", match.competition_id, competitions, previous?.competitionId],
    ["venue_id", match.venue_id, venues, previous?.venueId],
  ];
  for (const [field, id, table, previousId] of checks) {
    if (!id) continue;
    const row = await db.select({ id: table.id }).from(table).where(and(
      eq(table.id, id),
      eq(table.ownerId, ownerId),
      previousId === id ? undefined : isNull(table.deletedAt),
    )).limit(1).for("share");
    if (!row.length) return field;
  }
  return null;
}

export async function findInvalidEventReference(
  db: ReadDatabase,
  ownerId: string,
  match: z.infer<typeof matchInput>,
  events: Array<z.infer<typeof eventInput>>,
  previousEvents: EventReferences[] = [],
): Promise<string | null> {
  const normalizeUUID = (id: string) => id.toLowerCase();
  const teamIds = [...new Set(events.flatMap((event) => event.team_id ? [normalizeUUID(event.team_id)] : []))];
  const memberIds = [...new Set(events.flatMap((event) => event.team_member_id ? [normalizeUUID(event.team_member_id)] : []))];
  const ownedTeams = teamIds.length
    ? await db.select({ id: teams.id, deletedAt: teams.deletedAt }).from(teams).where(and(
      inArray(teams.id, teamIds),
      eq(teams.ownerId, ownerId),
    ))
    : [];
  const ownedMembers = memberIds.length
    ? await db.select({ id: teamMembers.id, teamId: teamMembers.teamId, deletedAt: teams.deletedAt }).from(teamMembers)
      .innerJoin(teams, eq(teamMembers.teamId, teams.id))
      .where(and(
        inArray(teamMembers.id, memberIds),
        eq(teams.ownerId, ownerId),
      ))
    : [];
  const ownedTeamRows = new Map(ownedTeams.map((team) => [normalizeUUID(team.id), team]));
  const ownedMemberRows = new Map(ownedMembers.map((member) => [normalizeUUID(member.id), member]));
  const previousById = new Map(previousEvents.map((event) => [normalizeUUID(event.id), event]));
  const participatingTeamIds = new Set(
    [match.home_team_id, match.away_team_id].flatMap((id) => id ? [normalizeUUID(id)] : []),
  );

  for (const [index, event] of events.entries()) {
    const eventTeamId = event.team_id ? normalizeUUID(event.team_id) : null;
    const previous = previousById.get(event.id);
    if (eventTeamId) {
      const team = ownedTeamRows.get(eventTeamId);
      if (!team || !participatingTeamIds.has(eventTeamId) || (team.deletedAt && previous?.teamId !== eventTeamId)) {
        return `events.${index}.team_id`;
      }
    }
    if (event.team_member_id) {
      const id = normalizeUUID(event.team_member_id);
      const member = ownedMemberRows.get(id);
      const memberTeamId = member && normalizeUUID(member.teamId);
      if (!memberTeamId || !participatingTeamIds.has(memberTeamId) || (eventTeamId && memberTeamId !== eventTeamId)
        || (member?.deletedAt && previous?.teamMemberId !== id)) {
        return `events.${index}.team_member_id`;
      }
    }
  }
  return null;
}
