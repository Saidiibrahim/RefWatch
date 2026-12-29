---
task_id: "01"
plan_id: PLAN_backend-simplification
plan_file: ./PLAN_backend-simplification.md
title: Capture behaviour and choose the release path
phase: Phase 1 - Capture behaviour and choose the release path
---

# Capture behaviour and choose the release path

**Completed 29 December 2026.** See the [results and owner decision](evidence/phase-01.md), [route inventory](evidence/http-contract.md) and [dependency map](evidence/dependencies.md). At handoff, hook discovery, live webhooks, native settings and managed restore were unverified. Read the [successor record](evidence/successor.md) for later checks. All commands below describe beta.4.

**Original scope.** The first batch is local tests and an inventory. No infrastructure is needed beyond a disposable local database.

## Record a baseline

- [x] Check HEAD, status, installed toolchain, existing results and actual hook trust before relying on safeguards. Read the [beta.4 release evidence](../backend-platform-migration/evidence/2026-07-21-beta4-release-prep.md). Use only the repository's local test configurations. Avoid shared credentials, personal records and live AI calls.
- [x] From `api/`, run `npm run typecheck`, `npm test`, `npm run test:db`, `npm run test:local:routes` and `npm run mutation:coverage`. Record suite totals separately. The July receipt of 455 unit, 43 DB and 19 mounted-route cases is a comparison point. The latter count is cases, not endpoint coverage.
- [x] Inventory the exact method/path pairs, status codes, required headers, error envelopes, dates, optional fields and snake_case mappings from `src/app.ts`, routes, webhook and Swift backend adapters. Extend `integration/routes.local.database.test.ts` with a scheduled fixture, an unrelated account and a match with a card, goal, multiple substitutions and two periods. Keep a standalone match fixture as well.
- [x] Simulate lost acknowledgement after commit and retry using a newly encoded iPhone request. Compare scheduled fixture ID, record counts, score, ordered events and metrics after a fresh pull. Characterize failures separately from agreed fixes in [task 03](TASK_03_contracts.md).
- [x] Record supported package commands, import/dependency graph of `scripts/`, schema and trigger dependencies, test configs, CI, operator HTML and runbook references. Capture count of statements and elapsed time across the same warm and cold test runs for match ingest and schedule writes. Use synthetic rows and sanitized metrics only.

## Decide before disturbing the release baseline

[The source manifest](https://github.com/Saidiibrahim/RefWatch/blob/9241a79a7ba676ebab8074880b40fb4071ea3ba2/api/scripts/prepare-production-greenfield-worker-lineage.mjs#L93) includes both package files, TypeScript and Wrangler configuration, selected scripts and declarations, plus recursive `src/` and `d1/migrations/`. The launch packet also pins schema 0017 and exact bindings. Test-only fixtures outside those paths are the safe first slice.

- [x] Recheck the actual deployed version, routable domains, authentication configuration, writes, user counts, retained records, database marker, role, schema, issuer, consumers, existing backups and rollback obligations with permitted read-only tools. Record counts and masked identifiers. Distinguish an unavailable check from a zero count. No live access is needed to write local tests.
- [x] Present a decision to the owner. **Should the restricted launch in [task 04](TASK_04_release.md) supersede the v3 procedure for RefWatch?** Include the risks, remaining evidence, fallback, pilot audience and whether any live users already exist. If live, plan an upgrade with continuity for existing accounts instead of closing access to them.

### Handoff to phases 02–04

- [x] Developed tasks 02 and 03 and their replacement checks together on an isolated branch. Retained beta.4 and the historical production receipts. The closed WorkOS candidate uses its own artifact, identities, checks and fallback. Live gates are tracked in [task 04](TASK_04_release.md).

### Decision record

- [x] At the decision, synchronize `ARCHITECTURE.md`, `api/README.md`, `docs/references/backend-migration-cutover.md`, `docs/RELIABILITY.md` (including stale v2 prose), `docs/SECURITY.md`, active migration plan and plan index. Preserve historical evidence as written. Refresh generated schema evidence only after corresponding database verification.

**Exit** — one current release authority, a fallback reference, route inventory, repeatable local fixture and discrepancy list. Unknown live state blocks dependent operations only.
