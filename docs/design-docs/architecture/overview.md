# Architecture Overview

RefWatch splits in-match execution and recovery on Apple Watch from planning, library management, history, and assistant features on iPhone. Shared domain models, timer rules, and persistence protocols live in `RefWatchCore`. The app shells compose the platform adapters.

## Backend boundary

1. An invited iPhone user starts hosted WorkOS AuthKit sign-in. The Swift SDK manages PKCE and Keychain session state.
2. The authenticated client sends the short-lived session token to the configured Worker. The API verifies the exact WorkOS issuer and client, then looks up the operator-admitted subject.
3. The API derives ownership from the internal `app_users.id`. All remote and local account operations use that UUID. The iPhone partitions local stores and queued work by backend environment and account.
4. The Hono app owns routes, validation, and transactions. The Worker adapter owns bindings and the database lifecycle. Drizzle and `pg` reach PlanetScale Postgres through Hyperdrive. A local Node adapter uses the same Hono app in contract tests.
5. A signed WorkOS webhook applies account lifecycle changes and keeps durable receipts. An operator explicitly admits each exact WorkOS subject.

[Account access](../../product-specs/account-access.md) · [Release and recovery](../../references/refwatch-release.md)

## Layering and workflows

- Apple Watch runs timing, penalties, haptics, and history locally. Shared timer logic emits semantic cues to its platform adapter.
- WatchConnectivity transfers account-bound results. The watch retries until the phone confirms persistence. An unassigned watch result stays in watch history, and a pending result from a previous account keeps its original owner.
- The iPhone app shell mounts an account only after resolving its internal ID. SwiftData provides offline working storage. Repository adapters persist and replay cloud operations.
- The assistant and match-sheet parser use authenticated iPhone requests. Hono forwards them to OpenAI with server-side credentials. The Watch runtime works independently of WorkOS, the API, the database, and OpenAI.

[Apple Watch architecture](watchos.md) · [iPhone architecture](ios.md) · [System and ownership diagram](../../../ARCHITECTURE.md)
