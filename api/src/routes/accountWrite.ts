import { and, eq, isNull } from "drizzle-orm";
import type { Context } from "hono";
import type { Database } from "../db/client";
import { accountDeletionRequests, appUsers } from "../db/schema";
import type { Env, Variables } from "../types";

type Transaction = Parameters<Parameters<Database["transaction"]>[0]>[0];

export class AccountClosedError extends Error {
  constructor(readonly requestedAt?: Date) {
    super("Account closed during request");
  }
}

/** Serialize product commits with account deletion and operator revocation.
 * Acquire a shared lock after parsing the body. Concurrent product writes
 * remain independent, while deletion takes an exclusive lock on this row. */
export function accountWrite<T>(
  c: Context<{ Bindings: Env; Variables: Variables }>,
  mutate: (tx: Transaction) => Promise<T>,
): Promise<T> {
  const owner = c.get("auth").appUserId;
  return c.get("db").transaction(async (tx) => {
    const [active] = await tx.select({ id: appUsers.id }).from(appUsers).where(and(
      eq(appUsers.id, owner), isNull(appUsers.deletedAt), isNull(appUsers.accessRevokedAt),
    )).for("share");
    if (!active) throw new AccountClosedError();
    // A lock wait can span a new receipt in a different table. Use a fresh
    // READ COMMITTED statement snapshot after acquiring the account lock.
    const [pending] = await tx.select({ requestedAt: accountDeletionRequests.requestedAt })
      .from(accountDeletionRequests).where(eq(accountDeletionRequests.appUserId, owner));
    if (pending) throw new AccountClosedError(pending.requestedAt);
    return mutate(tx);
  }, { isolationLevel: "read committed" });
}
