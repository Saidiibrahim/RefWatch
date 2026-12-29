import type { Database } from "../db/client";

/** A missing deployment prerequisite must not invalidate a device session. */
export class TargetUnavailableError extends Error {}

/** Dependencies supplied by the host to the shared Fetch application. */
export interface Runtime {
  environment: "production" | "staging" | "local";
  releaseId: string;
  writesEnabled: boolean;
  lifecycleEnabled: boolean;
  workosClientId?: string;
  workosIssuer?: string;
  workosWebhookSecret?: string;
  openAIAPIKey?: string;
  fetch: typeof globalThis.fetch;
  withDb<T>(work: (db: Database) => Promise<T>): Promise<T>;
}
