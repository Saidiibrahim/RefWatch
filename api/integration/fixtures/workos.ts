import { createHmac } from "node:crypto";
import { readFileSync } from "node:fs";
import { exportJWK, generateKeyPair, SignJWT } from "jose";
import type { Pool } from "pg";

export const clientId = "client_RefWatchLocal";
export const issuer = "https://api.workos.com/user_management/client_RefWatchLocalEnvironment";
export const webhookSecret = "synthetic-test-only-endpoint";
export const jwksUrl = `https://api.workos.com/sso/jwks/${clientId}`;
export const alice = "user_Alice";
export const bob = "user_Bob";
export const role = "pscale_api_local_contract";
export const grants = readFileSync(new URL("../../operations/runtime-grants.sql", import.meta.url), "utf8")
  .replaceAll("__RUNTIME_ROLE__", role);

export async function provisionFixtures(pool: Pool, environment: "staging" | "local") {
  if ((await pool.query("select 1 from workos_activation")).rowCount) return;
  await pool.query(`create role ${role} login`);
  await pool.query(grants);
  await pool.query(`insert into runtime_database_markers (marker,branch_id,environment)
    values ('refwatch:local-contract:branch','local-contract-branch',$1)`, [environment]);
  await pool.query("insert into workos_activation (client_id,issuer,environment) values ($1,$2,$3)",
    [clientId, issuer, environment]);
  await pool.query(`insert into app_users (workos_client_id,workos_user_id)
    values ($1,$2), ($1,$3)`, [clientId, alice, bob]);
}

export async function syntheticIssuer() {
  const current = await generateKeyPair("RS256");
  const previous = await generateKeyPair("RS256");
  const keys = await Promise.all([current, previous].map(async (key, index) => ({
    ...await exportJWK(key.publicKey), use: "sig", alg: "RS256", kid: index ? "previous" : "current",
  })));
  return {
    jwks: () => Response.json({ keys }),
    token(subject: string, claims: Record<string, unknown> = {}, old = false) {
      const now = Math.floor(Date.now() / 1000);
      return new SignJWT({
        sub: subject, sid: "session_Local", iss: issuer, client_id: clientId,
        iat: now, exp: now + 1800, ...claims,
      }).setProtectedHeader({ alg: "RS256", kid: old ? "previous" : "current" })
        .sign(old ? previous.privateKey : current.privateKey);
    },
  };
}

export function signedRequest(body: string, time = Date.now(), secret = webhookSecret): RequestInit {
  const signature = createHmac("sha256", secret).update(`${time}.${body}`).digest("hex");
  return {
    method: "POST", headers: { "Content-Type": "application/json", "WorkOS-Signature": `t=${time},v1=${signature}` },
    body,
  };
}

export function eventBody(subject: string, kind: string, id: string, at: string, name = "Test Referee") {
  return JSON.stringify({
    id: `event_${id}`, event: kind, created_at: at, context: {},
    data: {
      object: "user", id: subject, updated_at: at, created_at: at,
      email: "referee@example.invalid", email_verified: true, name,
    },
  });
}
