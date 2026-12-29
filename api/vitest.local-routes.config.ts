import { defineConfig } from "vitest/config";

const host = process.env.REFWATCH_CONTRACT_HOST;
export default defineConfig({
  test: {
    environment: "node",
    include: host === "database"
      ? [
        "integration/ledger-seal.database.test.ts",
        "integration/identity.database.test.ts",
        "integration/match-assessment-lifecycle.database.test.ts",
        "integration/recovery.database.test.ts",
        "integration/pitr.database.test.ts",
        "integration/upgrade.database.test.ts",
        "integration/deletion.database.test.ts",
      ]
      : [
        "integration/routes.local.database.test.ts",
        ...(host === "worker" || host === "node" ? ["integration/http-host.database.test.ts"] : []),
      ],
    fileParallelism: false,
    testTimeout: 30_000,
    hookTimeout: 60_000,
  },
});
