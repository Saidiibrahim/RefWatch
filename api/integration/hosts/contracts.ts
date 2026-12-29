import type { Runtime } from "../../src/runtime/contracts";

export interface LocalHostOptions {
  databaseURL: string;
  workosClientId?: string;
  workosIssuer?: string;
  workosWebhookSecret?: string;
  openAIAPIKey?: string;
  writesEnabled?: boolean;
  lifecycleEnabled?: boolean;
  intercepts?: (request: Request) => Response | Promise<Response>;
}

export interface LocalHost {
  url: string;
  close(): Promise<void>;
}

export const runtimeDatabaseUser = "pscale_api_local_contract";

export function assertLocalDatabaseURL(value: string): URL {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new Error("Expected the disposable loopback contract database URL");
  }
  const port = Number(url.port);
  if (url.protocol !== "postgresql:" ||
      url.hostname !== "127.0.0.1" || port < 49152 || port > 65535 ||
      url.username !== "postgres" || url.password ||
      url.pathname !== "/refwatch_local_routes" || url.hash ||
      url.search !== "?sslmode=disable") {
    throw new Error("Expected the disposable loopback contract database URL");
  }
  return url;
}

export function interceptedFetch(intercepts: LocalHostOptions["intercepts"]): Runtime["fetch"] {
  return async (input, init) => {
    const request = new Request(input, init);
    request.signal.throwIfAborted();
    if (!intercepts) return new Response("Upstream not configured for this test", { status: 502 });
    return intercepts(request);
  };
}
