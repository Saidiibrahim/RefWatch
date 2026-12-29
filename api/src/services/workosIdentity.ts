import { and, eq, sql } from "drizzle-orm";
import { z } from "zod";
import type { Database } from "../db/client";
import { accountDeletionRequests, appUsers, workosActivation, workosEvents } from "../db/schema";
import { TargetUnavailableError, type Runtime } from "../runtime/contracts";

export const subjectPattern = /^user_[a-zA-Z0-9]+$/;

export function identityConfig(runtime: Runtime) {
  const { workosClientId: clientId, workosIssuer: issuer, environment } = runtime;
  // Only the default WorkOS issuer mode is enabled for this deployment.
  // Its environment client ID can differ from the native application's ID.
  if (!clientId || !/^client_[a-zA-Z0-9]+$/.test(clientId)
      || !issuer || !/^https:\/\/api\.workos\.com\/user_management\/client_[a-zA-Z0-9]+$/.test(issuer)) {
    throw new TargetUnavailableError("WorkOS application configuration missing or invalid");
  }
  return { clientId, issuer, environment };
}

type Config = ReturnType<typeof identityConfig>;

function targetFilter(config: Config) {
  return and(
    eq(workosActivation.clientId, config.clientId),
    eq(workosActivation.issuer, config.issuer),
    eq(workosActivation.environment, config.environment),
    sql`exists (
      select from pg_constraint where conrelid = 'public.mutation_ledger_epochs'::regclass
      and conname = 'mutation_ledger_epochs_capture_retired_check' and contype = 'c' and convalidated
    )`,
  );
}

export async function verifyIdentityTarget(db: Database, runtime: Runtime): Promise<void> {
  const config = identityConfig(runtime);
  const [target] = await db.select({ clientId: workosActivation.clientId })
    .from(workosActivation).where(targetFilter(config));
  if (!target) throw new TargetUnavailableError("WorkOS activation or database release prerequisite is missing");
}

// One lookup binds the signed subject to the server-owned UUID and deployment.
// No provisioning, no profile matching and no writes on a read request.
export async function admittedAccount(db: Database, config: Config, subject: string) {
  const [row] = await db.select({
    appUserId: appUsers.id,
    email: appUsers.email,
    displayName: appUsers.displayName,
    deletedAt: appUsers.deletedAt,
    revokedAt: appUsers.accessRevokedAt,
    deletionRequestedAt: accountDeletionRequests.requestedAt,
  }).from(workosActivation)
    .leftJoin(appUsers, and(
      eq(workosActivation.clientId, appUsers.workosClientId), eq(appUsers.workosUserId, subject),
    ))
    .leftJoin(accountDeletionRequests, eq(appUsers.id, accountDeletionRequests.appUserId))
    .where(targetFilter(config));
  if (!row) throw new TargetUnavailableError("WorkOS activation unavailable");
  return row.appUserId === null ? null : { ...row, appUserId: row.appUserId };
}

const eventData = z.object({
  object: z.literal("user"),
  id: z.string().regex(subjectPattern),
});
const profile = eventData.extend({
  updated_at: z.iso.datetime({ offset: true }),
  email: z.string().max(512).nullable(),
  email_verified: z.boolean(),
  first_name: z.string().nullish(),
  last_name: z.string().nullish(),
  name: z.string().nullish(),
});
const envelope = z.object({
  id: z.string().regex(/^event_[a-zA-Z0-9]+$/),
  created_at: z.iso.datetime({ offset: true }),
  context: z.object({ client_id: z.string().optional() }).nullish(),
});

export const workosEvent = z.discriminatedUnion("event", [
  envelope.extend({ event: z.enum(["user.created", "user.updated"]), data: profile }),
  envelope.extend({ event: z.literal("user.deleted"), data: eventData }),
]);

export async function applyIdentityEvent(
  db: Database, config: Config, event: z.infer<typeof workosEvent>, payloadHash: string,
) {
  const { clientId } = config;
  const subject = event.data.id;
  const accountFilter = and(eq(appUsers.workosUserId, subject), eq(appUsers.workosClientId, clientId));
  return db.transaction(async (tx) => {
    const [target] = await tx.select({ clientId: workosActivation.clientId })
      .from(workosActivation).where(targetFilter(config));
    if (!target) throw new TargetUnavailableError("Unrecognized WorkOS activation");

    // Serialize with operator admission and all updates for the same subject.
    // The receipt PK independently serializes deliveries sharing an event ID.
    await tx.execute(sql`select pg_advisory_xact_lock(hashtextextended(${`workos:${clientId}:${subject}`}, 0))`);
    const [account] = await tx.select({
      id: appUsers.id, deleted: appUsers.deletedAt, revoked: appUsers.accessRevokedAt,
      watermark: appUsers.workosProfileUpdatedAt,
    }).from(appUsers).where(accountFilter).for("update");
    if (event.event !== "user.deleted" && (!account || account.revoked)) return "ignored";

    const [claimed] = await tx.insert(workosEvents).values({
      clientId, eventId: event.id, subject, kind: event.event, payloadHash,
    }).onConflictDoNothing().returning({ id: workosEvents.eventId });
    if (!claimed) {
      const [previous] = await tx.select({ hash: workosEvents.payloadHash }).from(workosEvents)
        .where(and(eq(workosEvents.clientId, clientId), eq(workosEvents.eventId, event.id)));
      return previous?.hash === payloadHash ? "duplicate" : "conflict";
    }
    if (!account || account.deleted) return "ignored";
    if (event.event === "user.deleted") {
      await tx.update(appUsers).set({
        deletedAt: new Date(event.created_at), updatedAt: new Date(),
      }).where(eq(appUsers.id, account.id));
      return "deleted";
    }
    const data = event.data;
    const updatedAt = new Date(data.updated_at);
    if (account.watermark && updatedAt <= account.watermark) return "ignored";
    const displayName = data.name?.trim() || [data.first_name, data.last_name].filter(Boolean).join(" ").trim();
    await tx.update(appUsers).set({
      displayName: displayName || null, email: data.email, emailVerified: data.email_verified,
      workosProfileUpdatedAt: updatedAt, updatedAt: new Date(),
    }).where(eq(appUsers.id, account.id));
    return "updated";
  });
}
