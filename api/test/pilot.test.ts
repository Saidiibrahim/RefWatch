import { describe, expect, it, vi } from "vitest";
import { pilotSettings, publicKeysOnly } from "../integration/pilotSettings";

const identity = {
  sandbox: true, client: "client_Local", issuer: "https://api.workos.com/user_management/client_Sandbox", subject: "user_Test",
};
const url = "https://api.workos.com/sso/jwks/client_Local";

describe("local pilot", () => {
  it("requires one explicit sandbox subject and refuses credentials and endpoint overrides", () => {
    expect(pilotSettings.parse(identity)).toEqual(identity);
    for (const change of [
      { sandbox: false }, { client: "client_a?redirect" }, { issuer: "https://invalid.test" }, { subject: ["user_Test"] },
      { subject: "name@example.invalid" }, { databaseURL: "postgresql://invalid.test" }, { password: "invalid" },
      { simulatorId: "booted" },
    ]) {
      expect(pilotSettings.safeParse({ ...identity, ...change }).success).toBe(false);
    }
  });

  it("makes one fresh, headerless GET for the current client's public keys only", async () => {
    const get = vi.fn<typeof fetch>().mockResolvedValue(Response.json({ keys: [] }));
    const intercept = publicKeysOnly(identity.client, get);
    for (const request of [
      new Request(url, { method: "POST" }), new Request(url + "?query"),
      new Request(url.replace("client_Local", "client_Other")), new Request(url.replace("https:", "http:")),
      new Request("https://api.openai.com/v1/responses"),
    ]) {
      expect((await intercept(request)).status).toBe(403);
    }
    expect(get).not.toHaveBeenCalled();
    const response = await intercept(new Request(url, { headers: { Authorization: "Bearer example", Cookie: "private" } }));
    expect(await response.json()).toEqual({ keys: [] });
    expect(get).toHaveBeenCalledExactlyOnceWith(url, { redirect: "error", signal: expect.any(AbortSignal) });
  });
});
