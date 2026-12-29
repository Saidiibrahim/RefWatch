import { readSyncJson } from "../utils/boundedJson";
import { and, eq, isNull, sql } from "drizzle-orm";
import { Hono } from "hono";
import { z } from "zod";
import { accountDeletionRequests, appUsers } from "../db/schema";
import type { Env, Variables } from "../types";

export const meRoutes = new Hono<{ Bindings: Env; Variables: Variables }>();

meRoutes.get("/", (c) => {
  const identity = c.get("auth");
  return c.json({
    appUserId: identity.appUserId,
    workosUserId: identity.workosUserId,
    email: identity.email ?? null,
    displayName: identity.displayName ?? null,
  });
});

const confirmation = z.strictObject({ appUserId: z.uuid(), workosUserId: z.string() });

meRoutes.post("/deletion-request", async (c) => {
  // A stale confirmation screen must never act on a newly selected account.
  const { appUserId, workosUserId } = c.get("auth");
  const input = confirmation.safeParse(await readSyncJson(c.req.raw));
  if (!input.success) return c.json({ error: "confirmation_required" }, 422);
  if (input.data.appUserId.toLowerCase() !== appUserId || input.data.workosUserId !== workosUserId) {
    return c.json({ error: "account_changed" }, 409);
  }
  const receipt = await c.get("db").transaction(async (tx) => {
    const [active] = await tx.select({ id: appUsers.id }).from(appUsers).where(and(
      eq(appUsers.id, appUserId), eq(appUsers.workosUserId, workosUserId),
      isNull(appUsers.deletedAt), isNull(appUsers.accessRevokedAt),
    )).for("update");
    if (!active) return null;
    // The runtime can supply only the authenticated ID, never a timestamp or
    // completion status. An interrupted request can recover its first receipt.
    await tx.execute(sql`insert into account_deletion_requests (app_user_id) values (${appUserId})
      on conflict (app_user_id) do nothing`);
    const [row] = await tx.select({ requestedAt: accountDeletionRequests.requestedAt })
      .from(accountDeletionRequests).where(eq(accountDeletionRequests.appUserId, appUserId));
    return row;
  });
  if (!receipt) return c.json({ error: "account_disabled" }, 403);
  return c.json({ requestedAt: receipt.requestedAt.toISOString() }, 202);
});
