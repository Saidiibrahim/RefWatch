import { once } from "node:events";
import type { Socket } from "node:net";
import { createAdaptorServer } from "@hono/node-server";
import { Pool } from "pg";
import { createApp } from "../../src/app";
import { createDatabase } from "../../src/db/client";
import type { Runtime } from "../../src/runtime/contracts";
import { rejectLegacyOverride } from "../../src/runtime/ingress";
import {
  assertLocalDatabaseURL, interceptedFetch, runtimeDatabaseUser, type LocalHost, type LocalHostOptions,
} from "./contracts";

export async function startNodeHost(options: LocalHostOptions & { poolSize?: number }): Promise<LocalHost> {
  const database = assertLocalDatabaseURL(options.databaseURL);
  database.username = runtimeDatabaseUser;
  const pool = new Pool({ connectionString: database.href, max: options.poolSize ?? 4, connectionTimeoutMillis: 5000 });
  const runtime: Runtime = {
    environment: "local",
    releaseId: "local-node",
    writesEnabled: options.writesEnabled === true,
    lifecycleEnabled: options.lifecycleEnabled === true && Boolean(options.workosWebhookSecret?.trim()),
    ...(options.workosClientId ? { workosClientId: options.workosClientId } : {}),
    ...(options.workosIssuer ? { workosIssuer: options.workosIssuer } : {}),
    ...(options.workosWebhookSecret ? { workosWebhookSecret: options.workosWebhookSecret } : {}),
    ...(options.openAIAPIKey ? { openAIAPIKey: options.openAIAPIKey } : {}),
    fetch: interceptedFetch(options.intercepts),
    async withDb(work) {
      const client = await pool.connect();
      try {
        return await work(createDatabase(client));
      } finally {
        client.release();
      }
    },
  };
  const app = createApp();
  const server = createAdaptorServer({
    fetch: (request) => rejectLegacyOverride(request) ?? app.fetch(request, runtime),
    overrideGlobalObjects: false,
  });
  const sockets = new Set<Socket>();
  server.on("connection", (socket: Socket) => {
    sockets.add(socket);
    socket.once("close", () => sockets.delete(socket));
  });

  let closing: Promise<void> | undefined;
  function close(): Promise<void> {
    closing ??= (async () => {
      const stopped = new Promise<void>((resolve) => server.close(() => resolve()));
      for (const socket of sockets) socket.destroy();
      await stopped;
      await pool.end();
    })();
    return closing;
  }

  try {
    const started = once(server, "listening");
    server.listen(0, "127.0.0.1");
    await started;
    const address = server.address();
    if (!address || typeof address === "string") throw new Error("Expected a loopback HTTP listener");
    return { url: `http://127.0.0.1:${address.port}`, close };
  } catch (error) {
    await close();
    throw error;
  }
}
