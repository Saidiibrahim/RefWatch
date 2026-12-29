# Architecture

RefWatch is a watch-first referee app. Apple Watch owns match timing, event entry, haptics, and local recovery. iPhone owns planning, post-match review, and cloud sync. The two apps share match rules and models through `RefWatchCore`.

## System shape

```text
Apple Watch local history → WatchConnectivity → iPhone SwiftData
iPhone → HTTPS → Cloudflare Workers → Hono → Drizzle and pg → Hyperdrive → PlanetScale Postgres
                          WorkOS session verification and lifecycle events
                          OpenAI proxy for assistant and match-sheet requests
```

The watch retains a completed match and its owner context until the iPhone acknowledges local persistence. iPhone saves the request and its operation ID before cloud upload. A retry reuses the same payload and key. A delayed Watch transfer cannot resurrect a deleted result. [Match delivery and recovery](docs/exec-plans/active/backend-simplification/evidence/watch-handoff.md)

Hono handles the Fetch request. The Worker adapter supplies the release and environment, a request-scoped database client, and outbound fetch. Drizzle defines the schema and queries. Drizzle Kit tracks the ordered SQL migrations. The local Node adapter lives in the integration suite and runs the same HTTP scenarios against PostgreSQL. Adding an API route ordinarily changes shared Hono code alone. [Hono app](api/src/app.ts) · [Worker adapter](api/src/runtime/worker.ts) · [HTTP tests](api/integration/routes.local.database.test.ts)

## Identity and ownership

An invited referee signs in on iPhone through hosted WorkOS AuthKit with PKCE. Keychain session state belongs to the WorkOS client. SwiftData and queued operations are scoped to the configured API, WorkOS client, and internal account. After verifying the expected issuer and client, the API looks up the opaque WorkOS subject in the operator-admitted account list. The resulting `app_users.id` is the authoritative owner UUID. [Account access](docs/product-specs/account-access.md)

`/webhooks/workos` processes signed lifecycle updates. Durable receipts make retries idempotent, and a deletion remains effective even if an older event arrives later. The Worker’s database role can maintain approved lifecycle fields and user-owned application data. Activation, admission, and deletion fulfillment use separate operator privileges. [Security boundaries](docs/SECURITY.md)

## Synchronization and recovery

Collection sync uses inclusive `updated_at >= updatedAfter` reads and deletion tombstones. Clients advance cursors after successful pulls, replay an overlap, and preserve pending local edits. Each mutable entity has a transaction lock and strictly increasing version. Match ingest saves its result, ordered events, metrics, and receipt in one transaction. A version conflict keeps the unsent copy available in History. [Reliability](docs/RELIABILITY.md)

The WorkOS successor keeps the historical schema and receipts through migration `0017` and rehearses the additive migrations through `0022`. A validated database constraint seals ledger capture. Removing old capture triggers and retiring provider resources are separate operations. [Schema evidence](docs/generated/db-schema.md) · [Retirement inventory](docs/exec-plans/active/backend-simplification/evidence/retirement.md)

## Where to read

- Platform and shared code. [System overview](docs/design-docs/architecture/overview.md) · [watchOS](docs/design-docs/architecture/watchos.md) · [iOS](docs/design-docs/architecture/ios.md) · [Shared services](docs/design-docs/architecture/shared-services.md)
- Backend development, release, and recovery. [API workspace](api/README.md) · [Pilot release procedure](docs/references/refwatch-release.md) · [Execution plan](docs/exec-plans/active/backend-simplification/PLAN_backend-simplification.md)
- Architecture decisions. [Design index](docs/design-docs/index.md) · [Core beliefs](docs/design-docs/core-beliefs.md)

Update the relevant design doc when boundaries change. Track cross-system changes in an active execution plan.
