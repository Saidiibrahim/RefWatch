---
task_id: "03"
plan_id: PLAN_backend-simplification
plan_file: ./PLAN_backend-simplification.md
title: Prove the same API works on two hosts
phase: Phase 3 - Prove the same API works on two hosts
---

# Prove the same API works on two hosts

**Complete locally.** [Baseline failures](evidence/phase-01.md) · [Match and assessment fixes](evidence/match-integrity.md) · [Watch recovery](evidence/watch-handoff.md)

- [x] Run the same Hono application behind [Node](../../../../api/integration/hosts/node.ts) and the [bundled Worker](../../../../api/integration/hosts/worker.ts) using real HTTP listeners. Compare the normalized scheduled-result response and verify host-specific negative cases.
- [x] Bind access to exact issuer, application and subject. Cover 401/403/503, two owners, revocation, deletion, signed events and retryable closures. Exercise bounded input, streaming completion and cancellation with synthetic upstreams.
- [x] Send an actual encoded iPhone scheduled result. Persist the operation key, body and base version. Confirm deterministic child order, replay after subsequent edits and fixture deletion, and protection against a delayed first upload after deletion.
- [x] Save the Watch result and owner before handoff. Acknowledge phone persistence before removing a queued result. Recover a pending final save. Preserve unresolved conflicts in History.
- [x] Test the SwiftData deletion queue, account changes during a suspended request, stale responses, failed commits, malformed pulls and missing references. Preserve drafts on loss of access.
- [x] Exercise timer, restart, shootout turns, Undo and safe discard on Apple simulators. Keep paired-device delivery in [task 04](TASK_04_release.md).

Run `npm run test:local:routes` and `npm run test:contracts` from `api/`. The Node adapter uses no Worker credentials. The workerd runner uses disposable connections in place of a managed tunnel. Real AuthKit testing uses the separate [sandbox launcher](../../../../api/README.md#sign-in-with-the-sandbox-account).
