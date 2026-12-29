import { Client } from "pg";
import type { Pool } from "pg";
import { createApp } from "../../src/app";
import { createDatabase } from "../../src/db/client";
import type { Runtime } from "../../src/types";
import { alice, bob, clientId, issuer, jwksUrl, provisionFixtures, role, syntheticIssuer, webhookSecret } from "../fixtures/workos";
import { localDatabaseURL } from "../localDatabase";
import { interceptedFetch, type LocalHost, type LocalHostOptions } from "./contracts";

export const host = process.env.REFWATCH_CONTRACT_HOST;
export const openAIAPIKey = "synthetic-upstream-token";
export const environment = host === "worker" ? "staging" : "local";
type Intercept = NonNullable<LocalHostOptions["intercepts"]>;
type Send = (path: string, init?: RequestInit) => Promise<Response>;

export async function startFixture(pool: Pool) {
  await provisionFixtures(pool, environment);
  const authority = await syntheticIssuer();
  const sessions = new Map([
    ["session-a", await authority.token(alice)],
    ["session-b", await authority.token(bob)],
    ["session-unadmitted", await authority.token("user_Unknown")],
  ]);
  let upstream: Intercept | undefined;
  const intercepts: Intercept = (request) => {
    if (request.url === jwksUrl && request.method === "GET") return authority.jwks();
    if (request.url === "https://api.openai.com/v1/responses" && upstream) return upstream(request);
    throw new Error("Unexpected outbound request");
  };

  async function start(writesEnabled: boolean, lifecycleEnabled: boolean) {
    const options: LocalHostOptions = {
      databaseURL: localDatabaseURL, intercepts, writesEnabled, lifecycleEnabled, openAIAPIKey,
      workosClientId: clientId, workosIssuer: issuer, workosWebhookSecret: webhookSecret,
    };
    let server: LocalHost;
    if (host === "routes") {
      const app = createApp();
      const url = new URL(localDatabaseURL);
      url.username = role;
      const runtime: Runtime = {
        ...options, environment, writesEnabled, lifecycleEnabled,
        releaseId: "mounted-local", fetch: interceptedFetch(intercepts),
        async withDb(work) {
          const client = new Client({ connectionString: url.href });
          try {
            await client.connect();
            return await work(createDatabase(client));
          } finally {
            await client.end();
          }
        },
      };
      return { send: async (path: string, init?: RequestInit) => app.request(path, init, runtime), close: async () => {} };
    }
    if (host === "node") {
      const { startNodeHost } = await import("./node");
      server = await startNodeHost(options);
    } else if (host === "worker") {
      const { startWorkerHost } = await import("./worker");
      server = await startWorkerHost(options);
    } else {
      throw new Error("Unknown contract host");
    }
    const send: Send = (path, init) => fetch(server.url + path, init);
    return { send, close: server.close };
  }

  const candidate = await start(true, true);
  return {
    ...candidate, start, authority,
    session(key: string) { return sessions.get(key) ?? key; },
    intercept(handler?: Intercept) { upstream = handler; },
  };
}
