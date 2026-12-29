# Retired execution paths

The Clerk-era baseline is `9241a79a7ba676ebab8074880b40fb4071ea3ba2` (beta.4). The WorkOS API commit `492b98b` removes 80 files from `api/`. The remaining sections also record operator pages and iPhone files withdrawn in the successor source. View an old file with `git show 9241a79:<path>`. Managed retirement has separate prerequisites. [Current release and fallback procedure](../../../../references/refwatch-release.md)

## Replacements

| Retired path | Current path and local proof |
| --- | --- |
| Cutover bundle import, encrypted handoff, launch packets and destructive rollback validators | Keep the historical records. Run shared API and migration checks, record the release and runtime target, then prove a compatible write-disabled fallback and a managed restore. Local dump and PITR rehearsals exercise recovery without a data reset. [Recovery evidence](recovery.md) |
| Clerk provisioning, lifecycle webhook, and runtime version-override authorization | Explicit WorkOS admission and signed lifecycle events, with fail-closed target and payload verification. Readiness identifies the served version and access mode. [Identity contracts](../../../../../api/integration/contracts/identity.ts) · [Runtime boundary](../../../../../api/src/runtime/worker.ts) |
| One-off 0016 and 0017 operators, test runners and environment-specific verification scripts | The historic SQL and receipts stay intact. The maintained database suite checks empty, populated, and upgrade paths, verifies schema and migration checksums, and proves denied writes under the runtime role. [Upgrade evidence](upgrade.md) · [Runtime grants](../../../../../api/operations/runtime-grants.sql) |
| Supabase Edge Function duplicates and Deno tests | Hono owns match ingest, match-sheet parsing, and assistant SSE. The same local Node and Workers HTTP scenarios verify ownership, stable replay, bounds, streaming, and cancellation. [API verification](../../../../../api/README.md) |
| Ledger mutation wrapper, Queue and D1 delivery handlers, replay and poison probes | Product writes use ordinary PostgreSQL transactions and explicit entity and account guards. Migration `0020` seals capture. The separate contraction SQL removes only matching capture triggers, with local tests for durable history and fail-closed removal. [Seal and contraction proof](phase-06-measurements.md) |
| Clerk Swift controller, sign-up screens, onboarding carousel, and unused Google assets | The candidate uses one iPhone sign-in screen and the native WorkOS AuthKit adapter. Watch match timing works offline. The account store, pairing boundary and recovery access checks use the admitted internal UUID. The shareable recovery export omits it. [Account access](../../../../product-specs/account-access.md) |

## Retained records and managed work

- Keep original migrations and Drizzle history through `0017`, the deterministic reference seed, old identity reconciliation receipts and guard, and the legacy Supabase SQL. Keep ledger epoch, revision, outbox, and delivery tables and their history. The repository still contains historical D1 migration SQL.
- Keep the iPhone sync contracts and the durable match backlog. The four disposable pilot collection lists are replaced by SwiftData row state and deletion intents. The `ownerSupabaseId` representation remains for compatibility. Prior local results and unassigned Watch records stay separate from new WorkOS accounts.
- Keep a WorkOS-compatible fallback with reads and signed lifecycle delivery enabled and product writes disabled. Preserve the ability to close all authenticated access while reconciling a restore. Prove live Hyperdrive, WorkOS delivery, and managed recovery before accepting pilot matches.
- Before physical trigger contraction, verify the target, seal, exact trigger set, complete delivery history, and a useful recovery point. Before retiring any provider resource, re-read current production and rehearsal bindings, scheduled triggers, consumers, pending or in-flight deliveries, D1 state, and retention needs. The [Phase 01 live readback](phase-01.md#live-readback) still showed one rehearsal schedule and one consumer on each rehearsal queue. Its empty backlog observation does not establish safe removal. The existing production Worker, legacy services, roles, keys, queues, and retained data need separate readback and disposition.

## Removed path inventory

The API counts are 44 scripts, eight runtime files, 17 unit suites, seven integration suites, and four runner configurations. The later sections include paths withdrawn outside the API commit.

## Old package operations and v3-only SQL readbacks

- `api/scripts/activate-production-greenfield-identity.d.mts`
- `api/scripts/activate-production-greenfield-identity.mjs`
- `api/scripts/apply-production-migration-0016.d.mts`
- `api/scripts/apply-production-migration-0016.mjs`
- `api/scripts/apply-production-migration-0017.d.mts`
- `api/scripts/apply-production-migration-0017.mjs`
- `api/scripts/create-ledger-poison-probe.mjs`
- `api/scripts/create-ledger-rehearsal-probe.mjs`
- `api/scripts/cutover-bundle.d.mts`
- `api/scripts/cutover-bundle.mjs`
- `api/scripts/encrypted-cutover-bundle.d.mts`
- `api/scripts/encrypted-cutover-bundle.mjs`
- `api/scripts/execute-production-greenfield-cutover.d.mts`
- `api/scripts/execute-production-greenfield-cutover.mjs`
- `api/scripts/greenfield-clean-target-readback.sql`
- `api/scripts/greenfield-launch-packet.d.mts`
- `api/scripts/greenfield-launch-packet.mjs`
- `api/scripts/greenfield-ledger-readback.sql`
- `api/scripts/greenfield-schema-readback.sql`
- `api/scripts/ledger-schema-contract.mjs`
- `api/scripts/mutation-group-order.d.mts`
- `api/scripts/mutation-group-order.mjs`
- `api/scripts/prepare-production-clerk-webhook.d.mts`
- `api/scripts/prepare-production-clerk-webhook.mjs`
- `api/scripts/prepare-production-greenfield-worker-lineage.d.mts`
- `api/scripts/prepare-production-greenfield-worker-lineage.mjs`
- `api/scripts/production-greenfield-baseline-readback-0015.sql`
- `api/scripts/provision-production-runtime.d.mts`
- `api/scripts/provision-production-runtime.mjs`
- `api/scripts/recheck-production-greenfield-cutover-provider-guards.d.mts`
- `api/scripts/recheck-production-greenfield-cutover-provider-guards.mjs`
- `api/scripts/replay-ledger-rehearsal.mjs`
- `api/scripts/rollback-packet.d.mts`
- `api/scripts/rollback-packet.mjs`
- `api/scripts/run-database-integration.sh`
- `api/scripts/run-local-database-integration.sh`
- `api/scripts/run-production-greenfield-identity-activation-database-integration.sh`
- `api/scripts/run-production-migration-0017-database-integration.sh`
- `api/scripts/supabase-candidate-snapshot.sql`
- `api/scripts/validate-cutover-bundle.mjs`
- `api/scripts/validate-greenfield-launch-packet.mjs`
- `api/scripts/validate-mutation-coverage.mjs`
- `api/scripts/validate-rollback-packet.mjs`
- `api/scripts/verify-ledger-rehearsal.mjs`

## Clerk bootstrap and ledger delivery

- `api/src/middleware/cutoverVersionOverrideGate.ts`
- `api/src/webhooks/clerk.ts`
- `api/src/services/identityProfiles.ts`
- `api/src/services/mutationContext.ts`
- `api/src/services/mutationLedger.ts`
- `api/src/services/mutationLedgerDelivery.ts`
- `api/src/services/userOnboarding.ts`
- `api/src/services/workerVersion.ts`

## Tests for the withdrawn procedures and their runners

- `api/test/clerkWebhook.test.ts`
- `api/test/cutoverBundle.test.ts`
- `api/test/encryptedCutoverBundle.test.ts`
- `api/test/greenfieldLaunchPacket.test.ts`
- `api/test/mutationGroupOrder.test.ts`
- `api/test/mutationLedgerDelivery.test.ts`
- `api/test/productionClerkWebhookPreparation.test.ts`
- `api/test/productionGreenfieldCutoverOrchestrator.test.ts`
- `api/test/productionGreenfieldIdentityActivation.test.ts`
- `api/test/productionGreenfieldProviderGuardRecheck.test.ts`
- `api/test/productionGreenfieldWorkerLineage.test.ts`
- `api/test/productionMigration0016.test.ts`
- `api/test/productionMigration0017.test.ts`
- `api/test/provisionProductionRuntime.test.ts`
- `api/test/rollbackPacket.test.ts`
- `api/test/supabaseCandidateSnapshot.test.ts`
- `api/test/validatorCli.test.ts`
- `api/integration/greenfieldReadback.database.test.ts`
- `api/integration/matches.database.test.ts`
- `api/integration/mutationLedger.database.test.ts`
- `api/integration/onboarding.database.test.ts`
- `api/integration/productionGreenfieldIdentityActivation.database.test.ts`
- `api/integration/productionMigration0016.database.test.ts`
- `api/integration/productionMigration0017.database.test.ts`
- `api/vitest.integration.config.ts`
- `api/vitest.local-database.config.ts`
- `api/vitest.production-greenfield-identity-activation-database.config.ts`
- `api/vitest.production-migration-0017-database.config.ts`

## Historical operator screens

- `CLERK_DASHBOARD_ACTIONS.html`
- `MIGRATION_APPROVALS.html`
- `MIGRATION_OPERATOR_ACTIONS.html`

## Duplicated Supabase edge code and Deno tests

- `RefWatchiOS/Core/Platform/Supabase/functions/assistant-responses/index.ts`
- `RefWatchiOS/Core/Platform/Supabase/functions/match-sheet-parse/contract.test.ts`
- `RefWatchiOS/Core/Platform/Supabase/functions/match-sheet-parse/contract.ts`
- `RefWatchiOS/Core/Platform/Supabase/functions/match-sheet-parse/fixtures.ts`
- `RefWatchiOS/Core/Platform/Supabase/functions/match-sheet-parse/index.test.ts`
- `RefWatchiOS/Core/Platform/Supabase/functions/match-sheet-parse/index.ts`
- `RefWatchiOS/Core/Platform/Supabase/functions/matches-ingest/index.ts`


## Withdrawn native authentication and welcome files

- `RefWatchiOS/Core/Platform/Auth/ClerkAuthController.swift`
- `RefWatchiOS/Core/Platform/Auth/ClerkAuthError.swift`
- `RefWatchiOS/Features/Authentication/Coordinators/AuthenticationCoordinator.swift`
- `RefWatchiOS/Features/Authentication/Models/WelcomeSlide.swift`
- `RefWatchiOS/Features/Authentication/Views/Components/OnboardingCardView.swift`
- `RefWatchiOS/Features/Authentication/Views/Components/OnboardingPageIndicator.swift`
- `RefWatchiOS/Features/Authentication/Views/SignInView.swift`
- `RefWatchiOS/Features/Authentication/Views/SignUpView.swift`
- `RefWatchiOS/Features/Authentication/Views/WelcomeView.swift`
- `RefWatchiOSTests/ClerkAuthControllerTests.swift`
- `RefWatchiOSTests/WelcomeSlideTests.swift`

The unused Google assets under `RefWatchiOS/Assets.xcassets/` covered 14 files in `GoogleLogo.imageset` and the `google-logo-dark-round*` and `google-logo-neutral-round*` image sets. The WorkOS sign-in flow uses the hosted page.

## Final source inventory against beta.4

The `api/scripts/` directory went from 45 files to three scripts totaling 129 lines. They check the runtime boundary, compare hosts and exercise mounted routes. The boundary check resolves the API root once so the compiler and Node agree when the checkout is reached via a symbolic link. Excluding Drizzle migration history and generated snapshots, `git diff --numstat 9241a79 3ce9bc6 -- api/src` shows 1,004 additions and 1,890 deletions, a net reduction of 886 lines. The operator statements for [activation](../../../../../api/operations/activate-workos.sql) and [admission](../../../../../api/operations/admit-subject.sql), the [sandbox launcher](../../../../../api/README.md#sign-in-with-the-sandbox-account) and the expanded contract tests are separate from that count.

- Removed the unused `RefWatchiOS/Core/Platform/ConnectivityClient.swift`, `Core/Extensions/CompletedMatch+Hashable.swift` and `Core/Protocols/ScheduleMetadataPersisting.swift`. Kept the active account-scoped WatchConnectivity path.
- Moved iPhone product sync from `Core/Platform/Supabase` into [Backend/Sync](../../../../../RefWatchiOS/Core/Platform/Backend/Sync). Removed the separate team, venue, competition and schedule UserDefaults backlog stores. SwiftData saves the deletion intent with its local change. One queue implementation handles retries, account changes and stale responses with a separate instance per account and collection. Match receipts, saved drafts, journal state and the durable Watch inbox still have distinct requirements.
- Removed four Xcode run phases that depended on an externally supplied list and could mask validator failures. The [explicit checker](../../../../../scripts/check-swift-changes.py) runs SwiftFormat in lint mode and SwiftLint once for the selected Swift sources. Existing GitHub workflows did not supply the Xcode list. Future callers should invoke the checker before their build. [Diagnostics](../../../../references/process/diagnostics.md)

These source changes leave live provider resources and previous signed builds untouched. See [Phase 05](../TASK_05_retirement.md) for the retention boundary.
