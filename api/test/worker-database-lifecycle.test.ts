import { beforeEach, describe, expect, it, vi } from "vitest";
import worker from "../src/index";

const hooks = vi.hoisted(() => ({
  connect: vi.fn(),
  end: vi.fn(),
  verifyDatabaseTarget: vi.fn(),
  verifyIdentityTarget: vi.fn(),
}));

vi.mock("pg", async (actual) => ({
  ...await actual<typeof import("pg")>(),
  Client: class {
    connect() { return hooks.connect(); }
    end() { return hooks.end(); }
  },
}));
vi.mock("../src/db/client", () => ({
  createDatabase: vi.fn(() => ({})),
  verifyDatabaseTarget: hooks.verifyDatabaseTarget,
}));
vi.mock("../src/services/workosIdentity", async (actual) => ({
  ...await actual<typeof import("../src/services/workosIdentity")>(),
  verifyIdentityTarget: hooks.verifyIdentityTarget,
}));

const bindings = {
  REFWATCH_ENV: "staging",
  WORKOS_WEBHOOK_SECRET: "fixture-only",
  WORKOS_EVENTS_MODE: "enabled",
  CF_VERSION_METADATA: { id: "fixture-worker-version", tag: "", timestamp: "" },
  HYPERDRIVE: {
    connectionString: "fixture-only",
    host: "127.0.0.1",
    port: 55432,
    user: "test",
    password: "test",
    database: "test",
    ip: "127.0.0.1",
    connect() { throw new Error("Unused raw socket binding"); },
  },
  EXPECTED_DATABASE_MARKER: "test-marker",
  EXPECTED_DATABASE_BRANCH_ID: "test-branch",
  EXPECTED_DATABASE_ROLE_ID: "test-role",
};

describe("Worker database connection lifecycle", () => {
  beforeEach(() => {
    vi.resetAllMocks();
    for (const hook of Object.values(hooks)) hook.mockResolvedValue(undefined);
  });

  it("leaves the database untouched until readiness or a database route", async () => {
    const response = await worker.fetch(new Request("http://localhost/health"), bindings);
    expect(response.status).toBe(200);
    expect(hooks.connect).not.toHaveBeenCalled();
    expect(hooks.end).not.toHaveBeenCalled();
  });

  it("releases the connection after database and identity target verification", async () => {
    const response = await worker.fetch(new Request("http://localhost/health/ready"), bindings);
    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toMatchObject({ access_mode: "read_only" });
    expect(hooks.connect).toHaveBeenCalledOnce();
    expect(hooks.verifyDatabaseTarget).toHaveBeenCalledOnce();
    expect(hooks.verifyIdentityTarget).toHaveBeenCalledOnce();
    expect(hooks.end).toHaveBeenCalledOnce();
    expect(hooks.verifyDatabaseTarget).toHaveBeenCalledBefore(hooks.verifyIdentityTarget);
    expect(hooks.verifyIdentityTarget).toHaveBeenCalledBefore(hooks.end);
  });

  it.each([{ WORKOS_EVENTS_MODE: "disabled" }, { WORKOS_WEBHOOK_SECRET: " " }])(
    "reports a reachable database but no serving readiness with the lifecycle fenced",
    async (settings) => {
      const response = await worker.fetch(new Request("http://localhost/health/ready"), {
        ...bindings, WRITE_MODE: "enabled", ...settings,
      });
      expect(response.status).toBe(503);
      await expect(response.json()).resolves.toMatchObject({
        status: "not_ready", database: "reachable", access_mode: "closed",
      });
      expect(hooks.end).toHaveBeenCalledOnce();
    },
  );

  it.each(["connect", "verifyDatabaseTarget", "verifyIdentityTarget"] as const)(
    "releases the connection when %s rejects",
    async (operation) => {
      hooks[operation].mockRejectedValueOnce(new Error("sensitive database configuration"));
      const response = await worker.fetch(new Request("http://localhost/health/ready"), bindings);

      expect(response.status).toBe(503);
      expect(await response.text()).not.toContain("sensitive database configuration");
      expect(hooks.end).toHaveBeenCalledOnce();
    },
  );
});
