import { execFile } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { getRequestListener } from "@hono/node-server";
import { Miniflare, type WorkerOptions } from "miniflare";
import {
  assertLocalDatabaseURL, interceptedFetch, runtimeDatabaseUser, type LocalHost, type LocalHostOptions,
} from "./contracts.ts";

export const workerDatabaseTarget = {
  marker: "refwatch:local-contract:branch",
  branchId: "local-contract-branch",
  environment: "staging",
  roleId: "local_contract",
} as const;

interface WorkerHostOptions extends LocalHostOptions {
  runtimePassword?: string;
  expectedMarker?: string;
  expectedBranchId?: string;
  expectedRoleId?: string;
  deploymentEnvironment?: "production" | "staging";
  omitHyperdrive?: boolean;
  omitVersionMetadata?: boolean;
}

const run = promisify(execFile);
const apiDirectory = fileURLToPath(new URL("../../", import.meta.url));
const textBinding = (value: string) => ({ type: "text", value } as const);

async function buildWorker() {
  const scratch = await mkdtemp(join(tmpdir(), "refwatch-worker-contract-"));
  try {
    // Wrangler augments NodeJS.ProcessEnv with deployed bindings. Keep this
    // build subprocess free of credentials and of the operator's home folder.
    const env: Record<string, string | undefined> = {
      PATH: process.env.PATH, HOME: scratch, XDG_CONFIG_HOME: scratch,
      WRANGLER_SEND_METRICS: "false", CLOUDFLARE_LOAD_DEV_VARS_FROM_DOT_ENV: "false",
    };
    // Exercise the exact input and bundling path used for the release.
    await run(join(apiDirectory, "node_modules", ".bin", "wrangler"), [
      "deploy", "--env", "production", "--dry-run", "--outdir", scratch, "--metafile",
    ], {
      cwd: apiDirectory,
      env: env as NodeJS.ProcessEnv,
      timeout: 60_000,
    });
    const config: { compatibility_date: string; compatibility_flags: string[] } =
      JSON.parse(await readFile(join(apiDirectory, "wrangler.jsonc"), "utf8"));
    const meta: { inputs: Record<string, unknown> } =
      JSON.parse(await readFile(join(scratch, "bundle-meta.json"), "utf8"));
    if (Object.keys(meta.inputs).some((path) => /(^|\/)(integration|@hono\/node-server|miniflare)\//.test(path))) {
      throw new Error("A test host dependency was bundled into the Worker");
    }
    return { config, contents: await readFile(join(scratch, "index.js"), "utf8") };
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
}

let bundledWorker: ReturnType<typeof buildWorker> | undefined;

export async function startWorkerHost(options: WorkerHostOptions): Promise<LocalHost> {
  const database = assertLocalDatabaseURL(options.databaseURL);
  database.username = runtimeDatabaseUser;
  // The interactive pilot uses SCRAM. Short, synthetic contract tests use trust.
  database.password = options.runtimePassword ?? "local-contract-only";
  const { config, contents } = await (bundledWorker ??= buildWorker());
  let miniflare: Miniflare | undefined;
  let closing: Promise<void> | undefined;
  function close(): Promise<void> {
    return (closing ??= miniflare?.dispose() ?? Promise.resolve());
  }

  try {
    const bindings: NonNullable<WorkerOptions["config"]["env"]> = {
      REFWATCH_ENV: textBinding(options.deploymentEnvironment ?? workerDatabaseTarget.environment),
      EXPECTED_DATABASE_MARKER: textBinding(options.expectedMarker ?? workerDatabaseTarget.marker),
      EXPECTED_DATABASE_BRANCH_ID: textBinding(options.expectedBranchId ?? workerDatabaseTarget.branchId),
      EXPECTED_DATABASE_ROLE_ID: textBinding(options.expectedRoleId ?? workerDatabaseTarget.roleId),
      WRITE_MODE: textBinding(options.writesEnabled === true ? "enabled" : "disabled"),
      WORKOS_EVENTS_MODE: textBinding(options.lifecycleEnabled === true ? "enabled" : "disabled"),
      ...(options.workosClientId ? { WORKOS_CLIENT_ID: textBinding(options.workosClientId) } : {}),
      ...(options.workosIssuer ? { WORKOS_ISSUER: textBinding(options.workosIssuer) } : {}),
      ...(options.workosWebhookSecret ? { WORKOS_WEBHOOK_SECRET: textBinding(options.workosWebhookSecret) } : {}),
      ...(options.openAIAPIKey ? { OPENAI_API_KEY: textBinding(options.openAIAPIKey) } : {}),
      ...(options.omitVersionMetadata ? {} : { CF_VERSION_METADATA: { type: "version-metadata" } }),
      ...(options.omitHyperdrive ? {} : {
        HYPERDRIVE: {
          type: "hyperdrive",
          id: "00000000000000000000000000000000",
          dev: { connectionString: database.href },
        },
      }),
    };
    const fetchUpstream = interceptedFetch(options.intercepts);
    miniflare = new Miniflare({
      enableDevRegistry: false,
      telemetry: { enabled: false },
      host: "127.0.0.1",
      port: 0,
      workers: [{
        config: {
          name: "refwatch-contract",
          compatibilityDate: config.compatibility_date,
          compatibilityFlags: config.compatibility_flags,
          env: bindings,
          manifest: {
            mainModule: "index.js",
            modulesRoot: apiDirectory,
            modules: { "index.js": { type: "esm", contents } },
          },
        },
        dev: {
          // Use the actual Worker socket so disconnects do not depend on Miniflare's router.
          unsafeDirectSockets: [{ host: "127.0.0.1", port: 0, proxy: false }],
          // Tests use synthetic fixtures. Only the explicit pilot permits a public JWKS fetch.
          outboundService: {
            type: "node-handler",
            handler: getRequestListener((request) => {
              // The local service receives HTTP. Restore the fixtures' upstream HTTPS URL.
              const url = new URL(request.url);
              url.protocol = "https:";
              return fetchUpstream(url, request);
            }, { overrideGlobalObjects: false }),
          },
        },
      }],
    });
    const url = await miniflare.unsafeGetDirectURL("refwatch-contract");
    return { url: url.origin, close };
  } catch (error) {
    await close();
    throw error;
  }
}
