# RefWatch API

[One Hono application](src/app.ts) handles iPhone sync, WorkOS lifecycle events, and two server-side OpenAI integrations. The [Worker entry point](src/runtime/worker.ts) owns Cloudflare bindings, release identity and request-scoped PostgreSQL connections through Hyperdrive. [Node](integration/hosts/node.ts) is a local contract test. Keep new product routes and SQL shared.

## Develop and verify

Use Node 26, npm and PostgreSQL server and client binaries on PATH. PostgreSQL 18 is the locally verified version. Run as an unprivileged user. Tests use temporary loopback clusters, generated signing keys, fake WorkOS sessions and local AI responses. No provider credentials are required.

```sh
cd api
npm ci
npm run check
```

| Command | What it proves |
| --- | --- |
| `npm run typecheck` | Worker build, portable TypeScript build and import boundary |
| `npm run types:check` | Wrangler binding declarations match the checked-in configuration |
| `npm test` | Request validation, signing and token claims, lifecycle controls and client cleanup |
| `npm run test:db` | Fresh and upgraded schema, role restrictions, deletion, concurrency, restore and capture retirement |
| `npm run test:local:routes` | Hono handlers against disposable PostgreSQL |
| `npm run test:contracts` | Real Node and local workerd HTTP sockets, including stream cancellation and an exact scheduled iPhone upload. Diff the normalized response. |
| `npm run dry-run` | Local production bundle without a deployment |

Run `npm run test:contracts:node` or `npm run test:contracts:worker` to isolate a host. The [CI workflow](../.github/workflows/api.yml) also reruns Node after removing the Worker packages. `npm run dev` starts a local, closed Worker. To smoke-test routing, call `GET /health`. A bare checkout has no database or secret bindings and returns `503` for readiness. Run `npm run types:generate` when binding names change.

## Sign in with the sandbox account

For interactive development, `npm run dev:pilot -- --ios` starts the bundled Worker and a **disposable local database**. It installs a Debug build with a separate bundle ID on the selected iPhone simulator. Open Device Hub to see that simulator. Run one launcher at a time on this Mac. Invocations share a build directory and stopping a second launcher on the same simulator could close the first app. Leave the command running. Sign in using the verified sandbox email and password, then sign out in Settings when done. Ctrl+C closes that app and discards the database. A new run creates a new account store, so do not use this for real matches.

On this development Mac the helper already has a local configuration. For a new workstation, follow [installation](../docs/references/getting-started/installation.md), install dependencies as above and create a private, ignored `api/.pilot.local.json` with just the following fields.

| Field | Source |
| --- | --- |
| `sandbox` | Boolean `true`. Verify the WorkOS project and sandbox first. The ID format cannot distinguish production. |
| `client` and `issuer` | The public native application ID and the exact default issuer from that sandbox. |
| `subject` | The single verified test user's WorkOS user ID. |
| `simulatorId` | A dedicated available iPhone simulator UUID from `xcrun simctl list devices available`. Optional for API-only use. |

Use `npm run dev:pilot` for the loopback URL alone. Keep the password in Keychain. Never put passwords, API keys, tokens, personal addresses or database URLs in the file. The app receives the temporary URL only at launch. The Worker permits one external GET destination, the configured client's public WorkOS signing keys. This exercises actual AuthKit sign-in and the local API. WorkOS lifecycle events, Hyperdrive transport and the AI upstream require separate checks. The helper never points a webhook at your Mac.

If setup fails, check the reported phase, local PostgreSQL binaries, sandbox settings and simulator availability. Build the Debug scheme in Xcode to see any compile diagnostics. Close the test app after an interrupted run. A closed public deployment intentionally cannot replace this local setup.

## How access works

The native iPhone app uses [AuthKit with PKCE](https://workos.com/docs/sdks/ios). A verified session identifies a WorkOS subject. The activated database maps it to one internal UUID. No endpoint creates a user implicitly. All product writes recheck the owner under a transaction lock. The iPhone and Worker must agree on the public application client and exact issuer.

- `GET /api/me` returns `appUserId`, `workosUserId`, `displayName` and `email`. A missing or invalid session receives `401`. Closed accounts receive `403`. Infrastructure failures remain retryable.
- `POST /api/me/deletion-request` checks both IDs, returns the original request time on retry and blocks further access. See the [operator procedure](../docs/exec-plans/active/backend-simplification/evidence/deletion.md).
- `POST /webhooks/workos` verifies a signed, bounded raw body. It handles only the three WorkOS user lifecycle events. Deletion wins over late updates and earlier user creation. Ordinary writes and lifecycle delivery have separate switches.
- Match ingestion uses a stable operation key, the frozen payload and a base version. A retry reuses the original receipt. A real conflict preserves the draft on the phone. An earlier deletion prevents a delayed upload from restoring the result.
- Assistant and sheet parsing use a server-only OpenAI key and disable upstream storage. Each returns unavailable if its key is absent. The API releases the database before calling the AI upstream.

## Schema and operations

Edit [schema.ts](src/db/schema.ts). Use `npm run db:generate` with a disposable local `DATABASE_URL`, review the forward SQL, snapshots and journal, then run the database suite. Never rewrite applied migrations. SQL-only triggers and constraints also require effective-catalog and behavior checks. The checked-in chain contains no automatic invitation, activation, provider cleanup or destructive contraction.

[Release, admission, recovery and fallback](../docs/references/refwatch-release.md) covers operational use. The [retirement index](../docs/exec-plans/active/backend-simplification/evidence/retirement.md) preserves the last revision of removed tools. The former Clerk client, provider rollback and v3 launch scripts are incompatible with this build.
