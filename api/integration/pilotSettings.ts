import { z } from "zod";

// WorkOS identifiers do not encode the environment. Use only the verified sandbox tuple.
export const pilotSettings = z.strictObject({
  sandbox: z.literal(true),
  client: z.string().regex(/^client_[a-zA-Z0-9]+$/),
  issuer: z.string().regex(/^https:\/\/api\.workos\.com\/user_management\/client_[a-zA-Z0-9]+$/),
  subject: z.string().regex(/^user_[a-zA-Z0-9]+$/),
  simulatorId: z.uuid().optional(),
});

export function publicKeysOnly(client: string, get: typeof fetch = fetch) {
  const endpoint = "https://api.workos.com/sso/jwks/" + client;
  return async (request: Request) => {
    if (request.method !== "GET" || request.url !== endpoint) return new Response(null, { status: 403 });
    // Never forward the request, its bearer header, cookies or redirects.
    const upstream = await get(endpoint, { redirect: "error", signal: AbortSignal.timeout(4500) });
    return new Response(upstream.body, {
      status: upstream.status, headers: { "Content-Type": "application/json" },
    });
  };
}
