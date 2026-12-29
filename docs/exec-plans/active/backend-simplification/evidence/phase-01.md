# Phase 01 baseline and release decision

29 December 2026 · RefWatch `9241a79` · migration branch · production reads around 07:40–07:46 UTC

> This is the dated decision record before the WorkOS direction. Use the [successor log](successor.md) for later results and current release gates.

## Decision

The owner selected **Adopt pilot** on 29 December. Plan a first group of 5–10 invited referees, one release candidate and one compatible, tested fallback. Keep Hono, Drizzle, Hyperdrive and Cloudflare Workers. [Task 04](../TASK_04_release.md) defines the proposed replacements for each v3 control. This is a planning decision only. No live action, release, deletion, merge or change of approved hashes follows.

The [v3 procedure](../../../../references/backend-migration-cutover.md#greenfield-initial-launch-procedure) remains authoritative until replacement checks pass review and the transition is explicitly recorded against an identified release. The current release has no public route. Keep it closed. Preserve the beta.4 baseline, the original activation records and reviewed migration history. The last deployed disabled Worker is a stop option, not a demonstrated recovery target for live referee data. The first pilot candidate and compatible recovery release are still to be selected.

A restricted launch is proportionate given the current zero accounts and zero application rows in the new system. Recheck before enabling anything. If anyone has joined, preserve their access and records and treat the change as an upgrade. Authoritative delivery, signature checks, pre-provisioning eligibility on both paths, end-to-end account isolation, signed devices, a working write stop and a timed restore remain open. Credentials never go to a pilot client. Decide acceptable data loss and downtime with the owner before real-data acceptance. Do not infer that restoring a two-day backup meets those needs.

## What failed in the product

1. **Lost receipt.** The first write committed. Sending the identical body and match key returned 200 and the stored timestamp. Rebuilding the same logical upload through the iOS repository returned 409 `idempotency_conflict` when replayed on the mounted API. Changing only the period UUIDs or only the top-level JSON property order independently produced the same 409. The backend hashes `JSON.stringify(raw)` on the decoded JSON object before any schema normalization is applied to that value. A different key order changes that input. Keep rejection of genuinely changed content.
2. **Fixture relationship.** The synthetic completed match retained its scheduled ID in iOS local history. Neither upload included `scheduled_match_id`. The API stored and returned null despite the linked schedule existing. The existing independent explicit-link server case succeeded. The Swift remote DTO also omits that field.
3. **What survived.** Before and after retries, the owner read exactly one 1–0 result, two periods, four events (goal, away yellow and two simultaneous home substitutions) and matching aggregate metrics. The second account saw no such result. The observed event positions on both pulls were 0, 1, 2, 3. The query has no child ordering guarantee. Preserve selection order for same-time substitutions in a follow-up test. The server retained the original result even while the client could not confirm it.

[Task 03](../TASK_03_contracts.md) owns the separate fixes. Require a stable persisted operation, correct schedule round trip, changed-body conflict protection, closure of the retry backlog and the separate watch final-save and transfer fixes before pilot use. Also check the journal tombstone mapping flagged by the [26-route inventory](http-contract.md). No production fixes were included here.

## Test evidence

Host versions were Node 26.13.1, npm 11.20.0, PostgreSQL 18.7, Xcode 27.3 and Swift 6.4.4. Existing modifications at start were the simplification plan and index. Project and user TOML entries trusted this checkout. No active local Git hook was found. Codex doctor reported strict configuration and hook discovery problems, so effective Codex safeguards were unverified. No check depended on them.

| Local check | Result |
| --- | --- |
| `npm run typecheck` and `npm test` in `api/` | Passed, 455 unit tests in 25 files |
| `npm run test:db` | 43 passed, split 23 current schema, 9 identity activation and 11 migration |
| `npm run test:local:routes` | 19 before and 21 after. Two new characterization/measurement cases pass with the current defects present. |
| `npm run mutation:coverage` | Passed, 36 tables, 23 captured, 13 excluded, five application and two control writers |
| `npm run worker:lineage:production:check` | Source-only manifest passed. No provider execution. |
| Standalone strict ES2022 typecheck of the mounted-route file | Passed after avoiding ES2023 array methods and omitting an absent optional stub argument. The package typecheck excludes integration files. |
| `RefWatchiOSTests/BackendCollectionCursorTests` | 6 passed on available iPhone 17e simulator, iOS 27.0, unsigned. No iPhone 15 Pro Max runtime installed. |

### Reproduction and measurement

The [iOS test](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/RefWatchiOSTests/BackendCollectionCursorTests.swift) uses in-memory SwiftData, the actual repository's queue and builder, a simulated lost transport receipt and the application's JSON encoder. It exports the first two attempts as synthetic XCTest attachments. The [mounted API test](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/api/integration/routes.local.database.test.ts) uses these [first](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/api/integration/fixtures/refwatch-synthetic-attempt-1.json) and [retry](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/api/integration/fixtures/refwatch-synthetic-attempt-2.json) bytes, manually supplies the adapter's match-ID key, discards the first receipt, and checks the independently committed result on disposable PostgreSQL. This joins two test stages. It does not exercise a live iPhone-to-Worker connection, real session token or Hyperdrive.

Run the iOS scheme with `-only-testing:RefWatchiOSTests/BackendCollectionCursorTests` on an available simulator. Use `xcrun xcresulttool export attachments --path <result.xcresult> --output-path <new-directory>`. Match the two `refwatch-synthetic-attempt-N` names in the manifest to the exported files. For future regression checks, compare a new pair using the same schedule ID and replace both fixtures together after review. Keep original bytes and property order. Synthetic IDs vary per run. The attached pair is frozen evidence of today's client, so rerunning the TypeScript test alone cannot validate a new client build.

| Mounted POST | Client statements | First insert median, 3 runs | Subsequent median, 30 samples | Subsequent p95 |
| --- | ---: | ---: | ---: | ---: |
| Scheduled fixture | 18 | 10.852 ms | 7.892 ms | 8.913 ms |
| Standalone match with two periods and four events | 28 | 14.369 ms | 10.324 ms | 12.849 ms |

[Raw samples](timings.csv) come from three fresh loopback clusters and test processes. In each, the activation and session were initialized first. The first sample per route was the first insert of that kind, followed by ten more distinct inserts, schedules first. Each request opened a fresh client. This is a route-level cold/warm comparison, not a cold database, Worker startup or production benchmark. Measure from request creation through JSON response decoding. Count `pg.Client.query` calls including BEGIN and COMMIT, excluding internal trigger statements. The shared wrapper contributes one barrier and eleven metadata calls. The timing effect of removing those calls has not been measured. p95 uses nearest rank.

To repeat the isolated measurement, run from `api/` in Bash. The filter changes only the final Vitest invocation in memory. Keep the loopback runner's safety checks and cleanup.

```bash
set -eo pipefail
for run in 1 2 3
do
  sed 's/vitest run --config vitest.local-routes.config.ts$/vitest run --config vitest.local-routes.config.ts --reporter=verbose --disableConsoleIntercept -t "measures schedule"/' scripts/run-local-route-matrix.sh | bash | grep '^Phase01'
done
```

## Live readback

Read-only, high confidence for the listed fields at observation time. [Dependencies](dependencies.md) describes intended configuration separately. Masked suffixes distinguish environments. No private rows or credential values are recorded.

| Source and method | Observed production state |
| --- | --- |
| PlanetScale MCP branch metadata and primary aggregate reads, `refwatch/main`, catalog `postgres` | Branch …bg34 ready. Production marker, environment and branch matched exactly. 36 tables, 383 columns, 18 migration rows. Head row 18 matched the local 0017 SQL hash. Nullable profile watermark present. 23 enabled capture triggers. This is a targeted check, not a new full catalog attestation. |
| PlanetScale identity and application counts | One verified greenfield receipt and matching activation. Zero legacy mappings, app users, devices, owned library, schedule, match, assessment, workout, page, AI, webhook, tombstone and idempotency rows in the checked tables. Five reference competitions and 54 reference teams. No historical Supabase read or deletion. |
| PlanetScale ledger and role membership | Zero epochs, revision rows, outbox events and deliveries. Current role …oedz has read-all and lacks write-all membership. Prepared …tj62 has both. This does not enumerate every effective grant. |
| PlanetScale branch backup listing | One 12-hour policy, two-day retention. Four recent backups, none protected. Latest successful backup completed 29 December 01:42 UTC and expires 31 December 01:40 UTC. Restore, recovery point and downtime untested. |
| Cloudflare deployed version, settings and Hyperdrive | Version …00ce48 receives 100% of the configured deployment. Writes and onboarding disabled. Current Hyperdrive …56ab matches the deployed role. Prepared …c55f matches the candidate role. Both report caching disabled and a connection limit of 10. Deployed Clerk instance and issuer match the pinned production target. No signing-secret binding observed. |
| Cloudflare domains, routes, DNS and subdomain settings | No matching production Worker custom domain, zone route or API DNS record. Workers.dev and preview disabled. Deployment allocation does not imply public traffic. |
| Cloudflare scheduled triggers and queue consumer/metrics reads | Production has zero schedules and zero consumers on both dedicated queues. D1 and producer bindings remain. **Rehearsal has one schedule and one consumer on each of its two queues.** All four queue backlog counts were zero at read time. No proof of empty D1, no in-flight work or permission to remove resources. |
| Clerk CLI scoped GETs and public issuer metadata | Production instance …xdac confirmed. Zero users, zero invitations returned and zero redirect URLs. Public issuer matches, password enabled and zero enabled social providers. Endpoint subscriptions, native registration, allowed origins and real delivery remain unverified. No live onboarding or webhook was attempted. |

Stripe Projects reported the Clerk link through project context. Its status command failed authentication. The project-pinned Clerk CLI and connected providers supplied the scoped reads above. The context command regenerated local CLI metadata and ignore entries. Restored the two previously clean tracked files and removed only the verified identical generated backup, preserving the whole project-state exclusion. No managed state was read directly.

## Handoff

Phase 01 covers the baseline and owner decision. Next, isolate tasks 02–03 and their build checks on a separate branch. Keep the reviewed source tree and fallback intact. The open admission, restore, signed-device and release checks belong to task 04. Do not shut down the rehearsal stack until its remaining dependencies and retention have been reviewed in task 06.

## Review record

The code reviewer verified the separated Swift and API proof and requested precise boundaries for local measurements and simulated receipt loss. The evidence reviewer checked the decision wording, recalculated the 66 timing samples and recommended distinguishing the raw decoded object from the validated DTO. Both reviews passed. The clarifications are incorporated above. Product corrections remain with task 03.
