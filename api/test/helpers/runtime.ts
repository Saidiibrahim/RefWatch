import type { Runtime } from "../../src/runtime/contracts";

export function testRuntime(overrides: Partial<Runtime> = {}): Runtime {
  return {
    environment: "local",
    releaseId: "unit-test",
    writesEnabled: false,
    lifecycleEnabled: false,
    fetch: async () => { throw new Error("Unexpected outbound request"); },
    withDb: async () => { throw new Error("Unexpected database access"); },
    ...overrides,
  };
}
