# WorkOS pilot verification

**29 December 2026 · Local sign-in and match recovery verified. Public pilot closed.**

The [plan](../PLAN_backend-simplification.md) starts from [beta.4](phase-01.md) at `9241a79`. The owner chose a fresh, invitation-only season for 5–10 referees. The separate WorkOS sandbox and closed staging Worker are the only new environments. No production credential, database, customer record, old queue or recovery material was migrated or removed.

## What a referee can do

Run `cd api && npm run dev:pilot -- --ios` on the configured development Mac and open the dedicated iPhone 15 Pro Max simulator in Device Hub. Use the verified test account via AuthKit. Keep the terminal running until finished. Sign out in Settings and stop the command with Ctrl+C. A separate Debug bundle, temporary loopback origin and disposable PostgreSQL cluster isolate the run. Stopping the launcher discards its temporary local PostgreSQL rows. This is for synthetic matches only. [Setup for another workstation](../../../../../api/README.md#sign-in-with-the-sandbox-account)

| Exercise | Observation |
| --- | --- |
| WorkOS staging setup | A separate RefWatch project, one registered native callback `ai.ibby.refwatch://auth/callback`, invitation-only signups, email and password with verification. Inspected hosted branding in light and dark mode. One administrator-created test account used a dedicated AgentMail inbox. No invitation email was exercised. |
| First native sign-in | The ad hoc signed Debug app on an iPhone 15 Pro Max simulator opened hosted AuthKit with PKCE. The inbox received the verification code for that account. The native callback returned and the local bundled Worker fetched WorkOS public keys. With no admission, `GET /api/me` returned 403 for the verified session. A staging identity alone grants no account data. |
| Admission and restoration | Admit the exact sandbox subject only in the disposable database. Relaunch produced `GET /api/me` 200 on the same account and an authenticated screen. Restored an interrupted timer and finished the match. |
| Write interruption | Two `POST /api/matches/ingest` attempts in read-only mode returned 503. The database had zero matches. History retained one result across relaunch. |
| Recovery | Restoring writes let the original upload retry automatically. A 200 response corresponded to one owned match, one period, three ordered events and one receipt. The counts stayed the same after another relaunch. This was a phone result. Physical Watch transfer is a separate check. |
| Session lifecycle | WorkOS recorded a refresh. Signing out and relaunching stayed signed out. Verified a second login and restoration using the repeatable launcher. Revoked the test sessions and checked zero active sessions. The single test user remains verified with a password. |
| Local isolation | The Debug pilot receives its configuration at launch. Only a GET for the configured client's public signing keys can leave the local Worker. The launcher uses a random local database login with SCRAM and closes the app, listener and temporary database on shutdown. No inbound webhook tunnel or live AI call participates. Rechecked the launch at `5a3ddb6`. The signed simulator app opened at Sign In with no embedded client or environment URL. Readiness returned `read_write` and an anonymous `GET /api/me` returned 401. Ctrl+C closed the pilot listener. |

During the first setup attempt a diagnostic exposed part of an unused fixture password. The fixture was replaced before use. Its private test artifacts were removed. The replacement credentials live in the developer's login Keychain. Never put typed secrets into XCTest activity logs. The checked-in UI tests use synthetic state only.

## Repeatable checks

| Scope | Result and limits |
| --- | --- |
| API at `3ce9bc6`, Node 26.13.1 and PostgreSQL 18.7 | `npm ci` and `npm run check`. 204 passing tests across 81 unit, 21 database, 31 mounted routes, 32 Node HTTP and 39 workerd HTTP cases. Both TypeScript builds, runtime boundary and generated types passed. Node's 32 tests also passed with Worker packages removed. `npm audit` found zero vulnerabilities. Wrangler dry run measured 1,003.65 KiB uncompressed and 243.98 KiB gzip. |
| Storage | [Fresh install and upgrade](upgrade.md), [match receipts](match-integrity.md), [account deletion](deletion.md), [dump and point-in-time restore](recovery.md) and [ledger retirement](phase-06-measurements.md) use isolated local PostgreSQL. No managed restore or Hyperdrive timings were measured. |
| Native packages | RefWatchCore at `3ce9bc6` passed 133 XCTest and 5 Swift Testing cases. RefWorkoutCore passed 7 tests. |
| iPhone | At `5a3ddb6`, the full RefWatchiOS suite passed 176 tests with no skips on the iPhone 17e simulator. After the setup icon correction at `db1a1dc`, all 29 focused account and configuration tests passed on a new iPhone 15 Pro Max simulator, including sign-in, storage, redirects, large text and deletion. These overlap the full suite. The separate hosted account exercise used the pilot simulator. |
| Watch | The full RefWatch Watch App suite at `5a3ddb6` passed 127 tests with no skips on a Series 9 (45 mm) simulator. [Handoff and hardware boundary](watch-handoff.md) |
| Apple checks at `db1a1dc` | Generic Release simulator and unsigned device builds passed, including the embedded Watch app. No staging client, pilot override or staging URL was present in either build. Production client configuration is intentionally unset. SwiftLint reported zero errors and five size or parameter-count warnings across 168 added, modified or renamed Swift files. Both tools passed on a selected group of 45 files including new or substantially rewritten components. Older files retain formatting drift. [Selected-file checker](../../../../../scripts/check-swift-changes.py) |
| Closed staging | Checked again at 10:53 UTC. Deployed the Worker from `492b98b` separately. Confirmed one active version and no Hyperdrive binding or secrets. `GET /health` returned 200, readiness returned 503 with `closed`, unauthenticated `GET /api/me` returned 401, and product writes and webhook delivery returned 503. Unknown routes returned 404. All responses specified `no-store`. The existing production Worker stayed closed. |

The five main suites passed 652 checks (204 API, 138 shared match, 7 workout, 176 iPhone and 127 Watch). The total includes shared scenarios exercised on multiple hosts and excludes the overlapping 29 account checks and isolated Node rerun. At `5a3ddb6`, a standalone Swift check compiled the production and Debug configuration code separately. Three negative checks failed on the prior code. All nine assertions passed after the fix. Release ignored both explicit and inherited process settings and could not enter the test shell. Debug accepted the paired loopback endpoint and client. Inspection of the optimized iPhone and embedded Watch executables for simulator and device found no test launch switches, injected snapshot key or mock workout provider.

The API check passed from a clean source export with independent `npm ci` and no ignored local settings. The first run exposed different logical and physical paths for the same folder on macOS. With matching compiler and Node roots, the actual symlinked build passed and a disposable copy containing an import of `src/runtime/worker.ts` in the shared application failed the boundary check. The workflow now tests both working directory forms. `actionlint` passed. Drizzle Kit's transitive `@esbuild-kit` loaders emitted deprecation notices. No forced transitive override was used.

The [unconfigured Release app](screens/release-setup-required.jpg) was launched on a new iPhone 15 Pro Max simulator with synthetic test sign-in arguments, an XCTest identifier and both production and staging process settings. It showed **RefWatch Setup Required**. That exercise also caught a missing SF Symbol. The corrected screen at `db1a1dc` uses `exclamationmark.triangle`. The iOS 27 simulator resolved all 54 unique static symbol names checked across the changed app sources.

The public readiness probe verifies runtime target checks and the presence of lifecycle configuration. Only an actual signed delivery can prove that the provider and the Worker use the same secret.

## Apple configuration review

A clean source export exposed a dependency on an ignored Xcode configuration file. The setup script also advised editing the Watch and widget entitlements by hand. Both apps still looked up the original group at runtime. `ios_auth_review` and `project_docs` identified the mismatch. The tracked base configuration now supplies simulator defaults and resolves one group for both products. Device signing still requires the developer's own identifiers and profiles.

On Xcode 27.3, the Watch and widget each had the expected group in the built `Info.plist` and the processed simulator entitlement file. The default group survived both a clean checkout and a legacy file with an empty group. A synthetic custom configuration changed both products together, including the copies embedded in the iPhone app. Debug loaded the synthetic staging pair. Release excluded that pair and retained the public Release configuration and registered callback. No xcconfig file shipped in either simulator bundle.

The setup script accepted valid identifiers, preserved the previous file on cancellation or invalid input, and replaced it atomically on confirmation. [Upgrade guidance](../../../../references/getting-started/installation.md) covers existing installations. These checks do not establish access to signed physical-device containers.

## Pull request checks

[PR 37](https://github.com/Saidiibrahim/RefWatch/pull/37) records the final GitHub checks and simulator results. These runs repeat the suites above. The original 652 checks are a snapshot of their listed revisions.

- At `31548a3`, a clean `npm ci` and `npm run check` passed 206 tests on Node 26.13.1 and PostgreSQL 18.7. They included 83 unit, 21 database, 31 mounted route, 32 Node HTTP and 39 workerd HTTP cases. The [two new webhook cases](../../../../../api/test/writeGate.test.ts) send signed fixtures with lifecycle delivery enabled. Omitting either the application client ID or the issuer returns `503 service_unavailable`, `Retry-After: 300` and `Cache-Control: no-store` without opening the database. The [match ingestion test](../../../../../api/integration/routes.local.database.test.ts) confirms a body one byte over the shared 2 MiB sync limit returns 413.
- The Watch sources at `91597d5` passed 128 tests on the Series 9 (45 mm) simulator with watchOS 27.0, including the new shared App Group check. The Swift packages at `f7f7ba4` passed 138 match and seven workout tests. The [penalties test](../../../../../RefWatchiOSUITests/MatchFlowParityUITests.swift) now scrolls to the native switch and verifies Extra Time stays off. It passed on an iPhone 15 Pro Max simulator with iOS 27.0.
- The [delayed receipt regression](match-integrity.md#edits-during-upload-29-december-2026) failed on the previous sync code. All 48 focused API client, cursor, collection write and queue tests passed on an iPhone 15 Pro Max simulator with the implementation in `aee8b73`. Only test helper visibility changed between this run and the commit. None of these simulator runs used an ignored signing file or skipped tests.
- The full iPhone 15 Pro Max run with the Apple sources at `cf40fae` passed 178 tests with no skips. On iPhone 17e, all five repetitions of each of the three focused replay, recovery and deletion tests passed. The clean Release simulator build had no errors or warnings. The GitHub push and pull request jobs each passed 206 API tests and repeated the Node suite with the Worker packages removed.

The updated five-suite total is 657 passing checks at the revisions above. It counts 206 API, 138 shared match, seven workout, 178 iPhone and 128 Watch tests. It excludes repetitions and focused reruns. The [Watch handoff notes](watch-handoff.md#local-completion-and-delivery) explain why the phone keeps its local receipts and how the first pending Watch snapshot is protected.

`match_reliability` reviewed the native switch change. `ios_auth_review` and `project_docs` checked replay during upload and the separate recovery path. `serving_review` verified the WorkOS error mapping, the existing upload limit and migrations 0018–0022. `watch_integrity_review` traced the Watch completion through durable phone receipt. Actual device transport and managed recovery remain release checks.

## UI evidence

These images show the app on simulators using no personal data. AuthKit passwords, account addresses, verification codes and provider screens are excluded.

| Flow | Screens |
| --- | --- |
| iPhone account entry | [Light](screens/account-entry-light.jpg) · [Dark with large text](screens/account-entry-large-dark.jpg) |
| iPhone shootout | [First kick](screens/phone-shootout-ready.png) · [Decided](screens/phone-shootout-decided.png) |
| Watch shootout | [First kick](screens/watch-shootout-ready.png) · [Decided](screens/watch-shootout-decided.png) · [Sudden-death reply](screens/watch-sudden-death-reply.png) · [Winner](screens/watch-sudden-death-winner.png) |

## Independent review and disposition

| Reviewers | Applied changes |
| --- | --- |
| `successor_code_risk`, `successor_docs_risk` | Preserved beta evidence against the original revision. Replaced the incompatible Clerk fallback with a compatible closed or read-only build. Separated local proof, current cloud checks, managed recovery and physical acceptance. |
| `identity_review`, `ledger_seal`, `host_boundary` | Bound admission to an immutable activation and runtime role checks. Added account and entity locking, a validated capture seal and guarded contraction. Corrected Fetch binding in workerd and closed database clients before AI streaming. |
| `staging_review`, `serving_review` | Isolated the closed staging Worker and the sandbox launcher. Restricted outbound requests, hardened temporary database cleanup, and stopped after a closed deployment where the live prerequisites were absent. Checked activation and admission against the same branch marker, client and issuer under transaction locks. Rechecked the canonical compiler path and the new symlinked CI exercise. |
| `restore_proof`, `upgrade_proof`, `deletion_fulfillment`, `account_recovery_review` | Rehearsed the previous schema, repeat delivery and erasure. Added restoration with the source stopped, independent identity reconciliation, closed lifecycle gates and a revocation race test under read committed isolation. |
| `ios_auth_review`, `ios_session_review` | Explicitly requested AuthKit, checked the native callback and discarded stale account callbacks, sessions and cached identities. Refused redirects, protected token and streaming requests, and distinguished denial from transient errors. Fixed misleading Watch diagnostics and tested deletion receipts. Rechecked the final mapping, receipt and formatting changes. Limited configuration overrides, synthetic sign-in, workout runtime and match restoration fixtures to Debug. Removed workout metadata and error descriptions from Watch diagnostics and suppressed the diagnostic observers in Release. Verified the corrected setup warning symbol. |
| `watch_integrity_review`, `watch_persistence`, `match_reliability` | Preserved unassigned results and the original owner across account changes. Required durable save before acknowledgement and a recoverable checkpoint before ending play. Guarded reset and discard on failed storage, corrected timer callback races and restored breaks and shootouts. Tested long names, sudden death, undo and rapid taps. |
| `match_integrity_review`, `collection_races`, `ios_auth_review` | Protected the exact scheduled upload and version, stale assessments, late deletes, recovery export and account isolation. Combined the four library and fixture queues. Checked rollback, stale success and failure, receipt owner and row validation, duplicate roster entries, and bounded retry of missing schedule references. |
| `swift_cleanup`, `project_docs`, `serving_review` | Removed obsolete adapters and fragile Xcode lint phases. Added an explicit, failure-propagating checker. Kept historical sources pinned, corrected stale release instructions and separated managed recovery from local rehearsal. Documented the durable schema owner, single local launcher and separate provider and Worker gates. |

## Deliberate limits

- Library and fixture edits on different devices still resolve in server write order. A later edit can replace an earlier one. Match uploads have stricter version and deletion safeguards. See [TD-006](../../../tech-debt-tracker.md). The fresh-season client does not import earlier test accounts' unscoped or disposable sync queues.
- The independent review recommended keeping physical acceptance and managed recovery open. The WorkOS lifecycle endpoint for `user.created`, `user.updated` and `user.deleted` is paused. The connector does not return the signing secret. A restricted managed database role, migration access, cache-disabled Hyperdrive and the real webhook secret are required to reach the next test. Production identities, configuration and distribution stay separate.
- Before inviting referees, complete the [release and recovery procedure](../../../../references/refwatch-release.md). Verify invitations and signed lifecycle delivery, restore onto an isolated provider branch, reconcile receipts and account state, and exercise the signed phone and paired Watch offline. Retain old provider resources until dependency, fallback and retention reviews are complete.
