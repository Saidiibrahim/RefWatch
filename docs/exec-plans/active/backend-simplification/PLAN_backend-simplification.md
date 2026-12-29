# RefWatch backend simplification

**29 December 2026 · Implementation and local acceptance complete · Managed pilot preparation open**

## Purpose / Big Picture

A referee should be able to time a match without connectivity, save the result once, and recover it on the right iPhone. Operate one Worker and one Postgres database. Let a normal release use the same repeatable checks each time. Keep infrastructure for the active product separate from evidence of the old migration.

## Context and Orientation

The owner chose an invitation-only pilot for 5–10 referees starting a new season, then requested WorkOS in place of Clerk. Keep Hono, Drizzle, Cloudflare Workers and Hyperdrive. [Product priorities](../../../PRODUCT_SENSE.md) put live timing and recovery ahead of cloud functionality. The [current architecture](../../../../ARCHITECTURE.md), [account contract](../../../product-specs/account-access.md) and [release procedure](../../../references/refwatch-release.md) describe this candidate.

[Phase 01](evidence/phase-01.md) records the closed beta.4 baseline, source `9241a79a7ba676ebab8074880b40fb4071ea3ba2`, schema 0017 and the old Clerk procedure. Keep that revision and its approvals attached to its original artifacts. No identity import, email linking or Clerk fallback applies to the WorkOS app. Public production is still closed.

## Plan of Work

| Phase | Deliverable | Evidence and remaining work |
| --- | --- | --- |
| [01](TASK_01_baseline.md) | Characterize the original service | [Contract](evidence/http-contract.md), [dependencies](evidence/dependencies.md), [owner decision](evidence/phase-01.md) |
| [02](TASK_02_runtime.md) | Isolate host-specific code | [Worker](../../../../api/src/runtime/worker.ts) supplies a [small runtime](../../../../api/src/runtime/contracts.ts) to [Hono](../../../../api/src/app.ts). |
| [03](TASK_03_contracts.md) | Prove parity, retry and recovery | [Shared HTTP tests](../../../../api/integration/http-host.database.test.ts), [match integrity](evidence/match-integrity.md), [Watch handoff](evidence/watch-handoff.md) |
| [04](TASK_04_release.md) | Establish a safe repeatable pilot | [Upgrade](evidence/upgrade.md), [recovery](evidence/recovery.md), [deletion](evidence/deletion.md). Managed and hardware checks remain open. |
| [05](TASK_05_retirement.md) | Retire migration-only execution paths | [Source inventory](evidence/retirement.md). Provider resources and retained records have a separate lifecycle. |
| [06](TASK_06_ledger.md) | Remove capture from ordinary serving | [Seal and local measurements](evidence/phase-06-measurements.md). Leave remote contraction and queue retirement pending. |

## Concrete Steps

1. Start at the [development instructions](../../../../api/README.md). Run `npm ci` and `npm run check` from `api/`. The database tests use disposable PostgreSQL. The Worker build is a dry run.
2. Run `swift test --package-path RefWatchCore` and `swift test --package-path RefWorkoutCore` from the repository root. Run both app schemes using the [test matrix](../../../references/testing/strategy.md).
3. For interactive verification on the configured development Mac, use `npm run dev:pilot -- --ios` from `api/`. Sign in with the dedicated sandbox user. Stop the process after testing. Each launch gets a disposable database.
4. Follow the [release gates](../../../references/refwatch-release.md) on a fresh, verified staging target before admitting other referees. Keep a private release record of exact targets, artifacts, observations and rollback. Never put credentials in the evidence directory.

## Progress

- [x] 01 recorded the original failures, current production state at observation time and choice of pilot.
- [x] 02–03 isolated Cloudflare, proved the same HTTP app on Node and workerd, upgraded dependencies and fixed match retries, ordering, schedule links and ownership.
- [x] 04 implemented admission, lifecycle, access revocation, deletion requests and fulfillment, and exercised local recovery. Created the isolated WorkOS project and one verified email/password account. Exercised the native callback and Worker with real sessions locally. Verified the isolated cloud Worker denies protected use while unconfigured.
- [x] 05 removed the old provider client, duplicate functions, cutover operators and launcher pages from this branch. Consolidated the iPhone sync queues and protected pending work during sign-out.
- [x] 06 removed capture and delivery code, sealed the schema, measured writes and rehearsed optional trigger removal on disposable targets.
- [x] During [PR 37](https://github.com/Saidiibrahim/RefWatch/pull/37), removed the simulator dependency on a private signing file and reconciled Watch and widget storage with the App Group used for signing. See the [configuration checks](evidence/successor.md#apple-configuration-review).
- [x] Reproduced and fixed [skipped match edits during upload](evidence/match-integrity.md#edits-during-upload-29-december-2026). Verified missing WorkOS identity settings produce retryable webhook responses before database access. See the [review checks](evidence/successor.md#pull-request-checks).
- [ ] 04 bind a restricted managed database and webhook secret, verify real lifecycle delivery and invitations, prove backup recovery and read-only fallback, then check signed paired devices and observe the limited pilot.
- [ ] 05–06 inventory outstanding deliveries and required retention at retirement time. Retire old live jobs, triggers and infrastructure only after managed recovery and the fallback window are proven. Track dependencies in [the debt register](../../tech-debt-tracker.md).

## Surprises & Discoveries

- Reconstructing an upload on the phone changed the serialized body and regenerated child IDs. An accepted scheduled result could retry forever and lose its fixture link. The phone now freezes the operation before sending it.
- A watch transfer can finish at the transport layer before the phone has saved anything. A positive application acknowledgment now follows durable persistence.
- A valid WorkOS session needs its own admission. A missing database or a closed Worker lifecycle gate must leave an otherwise valid local session recoverable. The WorkOS endpoint can also be paused independently. Check signed delivery before enabling access. The AuthKit request explicitly selects its hosted provider.
- An idle ledger still required twelve client statements per write. Preserving the ordinary database transaction and entity guards allowed the migration-only work to leave the request path.

## Decision Log

- Keep the Worker as the only production host. Use a real Node HTTP listener as a development contract test. Keep Drizzle/Postgres and the Fetch API explicit.
- Change app and server identity together. Keep the internal RefWatch UUID. Reject mixed historical owner state and require an immutable activation and explicit subject admission. Require the signed lifecycle endpoint before protected serving.
- The historical launch script hashes the old schema, provider and executable tree. Preserve that source in Git. Use the WorkOS release procedure for this candidate and a compatible write-disabled version for fallback.
- Prioritize the last match over a new kickoff. Support local recovery through full time, shootouts, interrupted transfer, account changes, conflicts and temporary write failures.

## Testing Approach

The [implementation log](evidence/successor.md) records suite counts, environment boundaries, review findings and proof. Synthetic test identities exercise ownership, message ordering, replay, deletion and fail-closed paths. The sandbox account exercises real credentials and session renewal. Keep cloud timings, hardware transfer and managed recovery distinct from local results.

## Constraints & Considerations

A copy of a database can inherit its marker. Confirm provider branch identity independently. An old backup can revive a revoked subject or lose an acknowledged match. Keep restored targets unreachable until reconciliation. Preserve former data, immutable migration history, backups and delivery material until retention is resolved. Never use a previous Clerk release to serve new accounts.

## Outcomes & Retrospective

One API handles product traffic. The iPhone uses one queue implementation with a separate instance for each account and collection, and the Watch can finish play offline. The implementation has a reproducible local sign-in and match test. Remaining risk is concentrated in live operations and physical device behavior. Keep this plan active until those outcomes and legacy retirement have a recorded disposition.
