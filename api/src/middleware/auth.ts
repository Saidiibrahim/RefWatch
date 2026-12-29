import { createMiddleware } from "hono/factory";
import { createRemoteJWKSet, customFetch, errors, jwtVerify } from "jose";
import { admittedAccount, identityConfig, subjectPattern } from "../services/workosIdentity";
import type { Env, Variables } from "../types";

// Cache public signing keys only. Each host supplies its own fetch transport.
// The configured client, never a token claim or request header, selects the URL.
const resolvers = new WeakMap<typeof globalThis.fetch, Map<string, ReturnType<typeof createRemoteJWKSet>>>();

function signingKeys(clientId: string, transport: typeof globalThis.fetch) {
  const clients = resolvers.get(transport) ?? new Map();
  if (!resolvers.has(transport)) resolvers.set(transport, clients);
  let keys = clients.get(clientId);
  if (!keys) {
    keys = createRemoteJWKSet(new URL(`https://api.workos.com/sso/jwks/${clientId}`), {
      [customFetch]: transport, timeoutDuration: 5000,
    });
    clients.set(clientId, keys);
  }
  return keys;
}

export async function verifyWorkosSession(request: Request, env: Env) {
  const authorization = request.headers.get("authorization");
  if (!authorization || authorization.length > 16384) return null;
  const token = /^Bearer ([^\s,]+)$/i.exec(authorization)?.[1];
  if (!token) return null;
  const { clientId, issuer } = identityConfig(env);
  try {
    const { payload } = await jwtVerify(token, signingKeys(clientId, env.fetch), {
      algorithms: ["RS256"], issuer,
      requiredClaims: ["sub", "sid", "client_id", "iat", "exp"],
    });
    if (payload.client_id !== clientId || !payload.sub || !subjectPattern.test(payload.sub)
        || typeof payload.sid !== "string" || !/^session_[a-zA-Z0-9]+$/.test(payload.sid)
        || typeof payload.iat !== "number" || payload.iat > Date.now() / 1000 + 30
        || payload.act !== undefined || (payload.aud !== undefined && payload.aud !== clientId)) return null;
    return payload.sub;
  } catch (error) {
    // Do not log the bearer token or mistake a network failure for sign-out.
    if (error instanceof errors.JWTInvalid || error instanceof errors.JWSInvalid
        || error instanceof errors.JWTClaimValidationFailed || error instanceof errors.JWTExpired
        || error instanceof errors.JWSSignatureVerificationFailed || error instanceof errors.JOSEAlgNotAllowed
        || error instanceof errors.JWKSNoMatchingKey || error instanceof errors.JOSENotSupported) return null;
    throw error;
  }
}

export function workosAuth() {
  return createMiddleware<{ Bindings: Env; Variables: Variables }>(async (c, next) => {
    let subject;
    try {
      subject = await verifyWorkosSession(c.req.raw, c.env);
    } catch {
      return c.json({ error: "authentication_unavailable" }, 503);
    }
    if (!subject) return c.json({ error: "unauthorized", message: "Valid bearer session required" }, 401);

    if (!c.env.lifecycleEnabled) {
      c.header("Retry-After", "300");
      return c.json({ error: "identity_updates_unavailable" }, 503);
    }
    const config = identityConfig(c.env);
    const identityOnly = c.req.path.startsWith("/api/assistant/") || c.req.path.startsWith("/api/match-sheet/");
    const denial = await c.env.withDb(async (db) => {
      const user = await admittedAccount(db, config, subject);
      if (!user) return c.json({ error: "account_mapping_required" }, 403);
      if (user.deletedAt || user.revokedAt) return c.json({ error: "account_disabled" }, 403);
      const retryingDeletion = c.req.method === "POST" && c.req.path === "/api/me/deletion-request";
      if (user.deletionRequestedAt && !retryingDeletion) {
        return c.json({ error: "account_deletion_pending", requestedAt: user.deletionRequestedAt.toISOString() }, 403);
      }
      c.set("auth", {
        workosUserId: subject, appUserId: user.appUserId,
        ...(user.email ? { email: user.email } : {}),
        ...(user.displayName ? { displayName: user.displayName } : {}),
      });
      if (!identityOnly) {
        c.set("db", db);
        await next();
      }
    });
    if (denial) return denial;
    if (identityOnly) await next();
  });
}
