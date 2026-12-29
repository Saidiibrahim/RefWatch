---
task_id: "06"
plan_id: PLAN_backend-simplification
plan_file: ./PLAN_backend-simplification.md
title: Remove the ledger without losing transactional guarantees
phase: Phase 6 - Remove the ledger without losing transactional guarantees
---

# Remove the ledger without losing transactional guarantees

**Application removal and local proof complete. Managed retirement remains separate.**

- [x] Delete scheduled delivery, Queue consumers, D1 sink, replay and encryption paths from this application. Remove the shared ledger lock and per-operation metadata from product writes. Retain ordinary database transactions, owner guards, receipt keys and per-entity conflict handling.
- [x] [Seal capture](../../../../api/src/db/migrations/0020_seal_capture.sql) without dropping history. Prove active, preparing and enforced epochs stop migration. A validated database constraint prevents later reactivation.
- [x] Rehearse the [separate contraction](../../../../api/operations/retire-capture.sql) on an isolated database. Verify the expected trigger set, repeat application, retained rows, unrelated triggers and continued serving. [Measured results](evidence/phase-06-measurements.md)
- [x] Exercise independent local recovery and replay. The offline upload queue and the Watch handoff are product features and remain operational.
- [ ] Complete the [managed restore and fallback gates](TASK_04_release.md). Check actual dependencies, writers, capture status, retained keys, in-flight jobs, failed deliveries and required archive access.
- [ ] With retention and operator review complete, stop remaining publishers, reconcile outstanding deliveries, then retire consumers and redundant resources in that order. Verify the served version and actual bindings after each change. Keep the seal and historical records. Apply physical trigger removal only where the expected catalog and independent recovery evidence match.

No production contraction, historical receipt deletion, queue purge or secret revocation is implied by the source changes.
