import { describe, expect, it, beforeAll } from "vitest";
import { verifyWorkosSession } from "../src/middleware/auth";
import { alice, clientId, issuer, jwksUrl, syntheticIssuer } from "../integration/fixtures/workos";
import { testRuntime } from "./helpers/runtime";

describe("signed WorkOS sessions", () => {
  let authority: Awaited<ReturnType<typeof syntheticIssuer>>;
  let calls = 0;
  beforeAll(async () => { authority = await syntheticIssuer(); });
  const runtime = testRuntime({
    workosClientId: clientId, workosIssuer: issuer,
    fetch: async (resource) => {
      expect(resource).toBe(jwksUrl);
      calls++;
      return authority.jwks();
    },
  });
  const request = (token: string) => new Request("https://local.invalid/api/me", {
    headers: { authorization: `Bearer ${token}` },
  });

  it("accepts current and previous published signing keys without a per-request JWKS call", async () => {
    for (const previous of [false, true, false]) {
      const token = await authority.token(alice, {}, previous);
      await expect(verifyWorkosSession(request(token), runtime)).resolves.toBe(alice);
    }
    expect(calls).toBe(1);
  });

  it.each([
    { iss: "https://api.workos.com/user_management/client_Other" }, { client_id: "client_Other" },
    { sub: "org_Jones" }, { sid: "not-a-session" }, { exp: 1 }, { iat: 4102444800 },
    { nbf: 4102444800 }, { aud: "other" }, { act: { sub: "operator" } },
    { sid: undefined }, { client_id: undefined }, { exp: undefined }, { iat: undefined },
  ])("rejects incorrectly scoped or invalid claims %o", async (claims) => {
    const token = await authority.token(alice, claims);
    await expect(verifyWorkosSession(request(token), runtime)).resolves.toBeNull();
  });

  it("rejects a forged signature, disallowed algorithm and malformed bearer input", async () => {
    const signed = await authority.token(alice);
    const [header, payload] = signed.split(".");
    for (const token of [`${header}.${payload}.Zm9v`, `eyJhbGciOiJub25lIn0.${payload}.`, "x", "x y", "x,y"]) {
      await expect(verifyWorkosSession(request(token), runtime)).resolves.toBeNull();
    }
  });

  it("distinguishes missing configuration or unavailable JWKS from an invalid session", async () => {
    const valid = request(await authority.token(alice));
    await expect(verifyWorkosSession(valid, testRuntime())).rejects.toThrow();
    await expect(verifyWorkosSession(valid, { ...runtime, fetch: async () => new Response(null, { status: 503 }) }))
      .rejects.toThrow();
  });
});
