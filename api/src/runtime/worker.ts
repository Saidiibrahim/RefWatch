import { Client } from "pg";
import { createApp } from "../app";
import { createDatabase, verifyDatabaseTarget } from "../db/client";
import { TargetUnavailableError, type Runtime } from "./contracts";
import { rejectLegacyOverride } from "./ingress";

// The checked-in release targets are closed and have no database attached.
// Bind Hyperdrive only after reviewing the role and branch for that target.
type Bindings = Partial<WorkerBindings> & { HYPERDRIVE?: Hyperdrive };

const app = createApp();
const fetchFromWorker = globalThis.fetch.bind(globalThis);

/** Normalize Worker bindings without exposing provider-specific objects to Hono. */
function workerRuntime(bindings: Bindings): Runtime | undefined {
  const environment = bindings.REFWATCH_ENV;
  const releaseId = bindings.CF_VERSION_METADATA?.id?.trim();
  if ((environment !== "staging" && environment !== "production") || !releaseId) return;

  const marker = bindings.EXPECTED_DATABASE_MARKER?.trim();
  const branchId = bindings.EXPECTED_DATABASE_BRANCH_ID?.trim();
  const roleId = bindings.EXPECTED_DATABASE_ROLE_ID?.trim();
  const connectionString = bindings.HYPERDRIVE?.connectionString;

  return {
    environment,
    releaseId,
    writesEnabled: bindings.WRITE_MODE === "enabled",
    lifecycleEnabled: bindings.WORKOS_EVENTS_MODE === "enabled" && Boolean(bindings.WORKOS_WEBHOOK_SECRET?.trim()),
    ...(bindings.WORKOS_CLIENT_ID ? { workosClientId: bindings.WORKOS_CLIENT_ID } : {}),
    ...(bindings.WORKOS_ISSUER ? { workosIssuer: bindings.WORKOS_ISSUER } : {}),
    ...(bindings.WORKOS_WEBHOOK_SECRET ? { workosWebhookSecret: bindings.WORKOS_WEBHOOK_SECRET } : {}),
    ...(bindings.OPENAI_API_KEY ? { openAIAPIKey: bindings.OPENAI_API_KEY } : {}),
    fetch: fetchFromWorker,
    async withDb(work) {
      if (!connectionString || !marker || !branchId || !roleId) {
        throw new TargetUnavailableError("Database bindings are incomplete");
      }
      const client = new Client({ connectionString, connectionTimeoutMillis: 5000 });
      try {
        try {
          await client.connect();
          await verifyDatabaseTarget(client, { environment, marker, branchId, roleId });
        } catch {
          throw new TargetUnavailableError("Database target unavailable");
        }
        return await work(createDatabase(client));
      } finally {
        await client.end().catch(() => console.warn("Could not close database connection"));
      }
    },
  };
}

export default {
  fetch(request: Request, bindings: Bindings) {
    const denied = rejectLegacyOverride(request);
    if (denied) return denied;
    const runtime = workerRuntime(bindings);
    if (!runtime) {
      return Response.json(
        { status: "not_ready" },
        { status: 503, headers: { "Cache-Control": "no-store" } },
      );
    }
    return app.fetch(request, runtime);
  },
} satisfies ExportedHandler<WorkerBindings>;
