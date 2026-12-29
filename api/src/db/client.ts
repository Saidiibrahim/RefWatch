import { drizzle, type NodePgDatabase } from "drizzle-orm/node-postgres";
import type { Client, ClientBase, PoolClient } from "pg";
import { safeRuntimeRole } from "./privileges";
import * as schema from "./schema";

export type Database = NodePgDatabase<typeof schema>;

export interface DatabaseTarget {
  environment: "production" | "staging";
  marker: string;
  branchId: string;
  roleId: string;
}

export function createDatabase(client: Client | PoolClient): Database {
  return drizzle(client, { schema });
}

export async function verifyDatabaseTarget(client: ClientBase, target: DatabaseTarget): Promise<void> {
  const result = await client.query<{
    branch_id: string;
    environment: string;
    current_user: string;
  }>(`
    select marker.branch_id, marker.environment, current_user
    from public.runtime_database_markers marker
    where marker.marker = $1 and (${safeRuntimeRole})
  `, [target.marker]);
  const [row] = result.rows;
  if (result.rowCount !== 1 || row?.branch_id !== target.branchId || row.environment !== target.environment) {
    throw new Error("Database marker does not match the deployment");
  }
  if (row.current_user !== `pscale_api_${target.roleId}`) {
    throw new Error("Database role does not match the deployment");
  }
}
