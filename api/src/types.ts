import type { Database } from "./db/client";
import type { Runtime } from "./runtime/contracts";

export type { Runtime } from "./runtime/contracts";
export type Env = Runtime;

export interface AuthenticatedIdentity {
  workosUserId: string;
  appUserId: string;
  email?: string;
  displayName?: string;
}

export interface Variables {
  auth: AuthenticatedIdentity;
  db: Database;
}
