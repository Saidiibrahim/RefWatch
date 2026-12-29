# Backend dependency inventory

> Historical evidence at `9241a79a7ba676ebab8074880b40fb4071ea3ba2`. Commands and identities below refer to beta.4. See the [current API](../../../../../api/README.md) and [implementation log](successor.md).

Phase 01 source inspection at `9241a79`. This records tracked source and configuration. Live resource status belongs in the provider readback.

## Package commands and tests

| Purpose | Commands from `api/` | Dependency and disposition |
| --- | --- | --- |
| Worker | `dev`, `dry-run`, `deploy` | Wrangler reads `wrangler.jsonc` and bundles `src/index.ts`. Keep development and dry-run. Separate production deployment from ordinary local checks. |
| Unit and types | `typecheck`, `test`, `test:watch` | Typecheck covers `src/` and `test/` plus two configs. Vitest unit tests use `vitest.config.ts`. Typecheck currently excludes `integration/`. |
| Disposable database | `test:db`, `test:db:identity-activation`, `test:db:migration-0017`, `test:local:routes` | `test:db` chains the local schema/onboarding suite and two isolated bootstrap/migration suites. The local route suite boots its own Postgres cluster and exercises mounted Hono handlers. Preserve its coverage when replacing migration-specific runners. |
| Schema | `db:generate`, `db:migrate` | Drizzle config binds the schema and append-only migration journal. The migrate command consumes the configured database URL and should be scoped to disposable Postgres for baseline checks. |
| Historical remote tests | `test:db:historical:planetscale-rehearsal` | `run-database-integration.sh` provisions and deletes a PlanetScale role and runs the broad `vitest.integration.config.ts`. Exclude from the local baseline. |
| Completed bootstrap | `db:migrate:production:0016`, `db:migrate:production:0017`, `identity:activate:production`, paired `:check` commands | One-shot DDL and activation helpers. Preserve the SQL, historical receipts, and fresh/upgrade tests. Remove the command entry points only once successor checks cover still-needed procedures. |
| v3 source and acceptance | `cutover:production`, `cutover:production:check`, `worker:lineage:production:check`, `clerk:webhook:production:check`, `launch:validate`, `rollback:validate` | Source-only and packet checks share production helper dependencies. The executable broker currently requires provider guard and continuation callbacks that its CLI does not supply. |
| Historical migration and ledger | `cutover:validate`, `mutation:coverage`, `mutation:poison-rehearsal` | Bundle verification uses the historical import pipeline. Coverage assumes capture triggers derived from historical DDL and `withMutation` in writer files. Poison probe is a ledger rehearsal operation. |

The tracked GitHub workflows are Secret Scan, Claude Code and Claude Code Review. There is no tracked backend test workflow. The new contract tests can run locally through the existing route runner before any CI or manifest changes.

## Direct script dependencies

Names below omit the `.mjs` suffix. An arrow points from a caller to a module it imports or invokes.

```text
execute-production-greenfield-cutover
  -> greenfield-launch-packet
  -> prepare-production-clerk-webhook
  -> prepare-production-greenfield-worker-lineage
recheck-production-greenfield-cutover-provider-guards
  -> greenfield-launch-packet, prepare-production-clerk-webhook,
     prepare-production-greenfield-worker-lineage, provision-production-runtime
prepare-production-greenfield-worker-lineage
  -> greenfield-launch-packet, prepare-production-clerk-webhook,
     provision-production-runtime
prepare-production-clerk-webhook -> greenfield-launch-packet
validate-greenfield-launch-packet -> greenfield-launch-packet
greenfield-launch-packet -> provision-production-runtime, rollback-packet
validate-rollback-packet -> rollback-packet
activate-production-greenfield-identity and apply-production-migration-0017
  -> greenfield-launch-packet, apply-production-migration-0016,
     provision-production-runtime
validate-cutover-bundle -> encrypted-cutover-bundle -> cutover-bundle
create-ledger-rehearsal-probe and verify-ledger-rehearsal -> ledger-schema-contract
replay-ledger-rehearsal -> ledger-schema-contract, mutation-group-order
```

The broker uses a callback for the live provider guard. The guard script's references to the preparation modules do not wire it into the CLI. Retire importers and matching `.d.mts` declarations together. Keep shared validators reachable until their last test runner and operational caller have either migrated or retired.

## Schema, triggers and host coupling

- `0010` establishes ledger epoch, entity revision, outbox event and delivery tables, plus capture and immutability triggers. `0011` changes epoch protection, `0012` protects the delivery envelope, `0013` hardens capture permissions, and `0015` adds an envelope bound. The current capture function acquires a shared lock and checks the enforced epoch before touching outbox tables. The Worker transaction wrapper supplies the matching lock and metadata. Capture inactivity alone leaves those statements in the request path.
- `0016` adds Clerk webhook delivery receipts with distinct capture and immutability triggers. It also enforces greenfield bootstrap, protects activated identity receipts and validates the original identity registry and provenance. `0017` adds the Clerk profile event watermark. Retiring capture leaves those independent identity protections, ordering rules, tombstones and per-entity locks in place. Retire ledger objects through a forward migration tested against the effective catalog and fallback binary.
- Wrangler routes to `src/index.ts`, which exposes fetch, scheduled and queue handlers. The rehearsal config declares D1, Queue producer and consumers, a DLQ and cron. The production config declares D1 and a producer without equivalent consumer or cron entries. Verify deployed state independently. Keep Hyperdrive, target verification and the Worker HTTP path when retiring delivery handlers.

## Release pins and documentation

- [Worker-lineage source loader](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/api/scripts/prepare-production-greenfield-worker-lineage.mjs#L93) pins the package and lock, Wrangler and TypeScript config, selected scripts and declarations, and recursively all `src/` and `d1/migrations/` files. The [launch validator](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/api/scripts/greenfield-launch-packet.mjs#L133) also binds migration 0017, its snapshot and exact provider evidence. A test file outside that manifest can establish behaviour without altering its source baseline.
- [Cutover runbook](../../../../references/backend-migration-cutover.md#cutover-and-rollback), [API README](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/api/README.md), [architecture](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/ARCHITECTURE.md), [security](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/docs/SECURITY.md) and [migration plan](../../backend-platform-migration/PLAN_backend-platform-migration.md) are the core documentation surfaces. The runbook requires v3 for active closeout. [Reliability](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/docs/RELIABILITY.md#cutover-evidence) still includes v2 prose. Reconcile that wording with the owner-approved release path.
- Root `MIGRATION_APPROVALS.html`, `MIGRATION_OPERATOR_ACTIONS.html` and `CLERK_DASHBOARD_ACTIONS.html` appear in dated preparation and operator evidence. Index their final historical revision and the records that depend on them before removing active copies. Preserve original authorizations and schema readbacks. The [migration evidence index](../../backend-platform-migration/evidence/README.md) is the existing entry point for those records.
