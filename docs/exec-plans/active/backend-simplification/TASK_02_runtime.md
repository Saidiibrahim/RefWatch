---
task_id: "02"
plan_id: PLAN_backend-simplification
plan_file: ./PLAN_backend-simplification.md
title: Move platform details to the Worker entry point
phase: Phase 2 - Move platform details to the Worker entry point
---

# Move platform details to the Worker entry point

**Complete for the candidate.** [Implementation log](evidence/successor.md) · [API development](../../../../api/README.md)

- [x] Keep a single [Hono application](../../../../api/src/app.ts). Use [Runtime](../../../../api/src/runtime/contracts.ts) for request-scoped database access, identity configuration, lifecycle and write controls, release identity and outbound Fetch.
- [x] Contain Workers metadata, generated bindings, Hyperdrive and client disposal in the [host adapter](../../../../api/src/runtime/worker.ts). Validate the marker, branch, environment, runtime role and effective privileges before serving.
- [x] Close the database before starting a third-party AI request. Test cleanup on success and failure. Supply the correct receiver for Fetch in workerd.
- [x] Add the shared TypeScript build and [import check](../../../../api/scripts/check-runtime-boundary.mjs). Cover missing configuration, marker or role drift and rejection of legacy override requests.
- [x] Keep Node in the test harness. The deployed runtime stays on Workers.

Run `npm run typecheck`, `npm run types:check` and `npm run dry-run` from `api/`. The release pipeline also runs [the two-host scenarios](TASK_03_contracts.md). A successful dry run establishes bundle construction only.
