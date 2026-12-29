---
task_id: "04"
plan_id: PLAN_backend-simplification
plan_file: ./PLAN_backend-simplification.md
title: Replace one-time cutover machinery with a repeatable release
phase: Phase 4 - Replace one-time cutover machinery with a repeatable release
---

# Replace one-time cutover machinery with a repeatable release

**Candidate verified locally. Managed pilot still closed.** The [release and recovery runbook](../../../references/refwatch-release.md) is the operational procedure for WorkOS. The [historical launch record](evidence/phase-01.md) describes the Clerk baseline.

## Delivered

- [x] Build a compatible closed and read-only fallback with independent product-write and identity-lifecycle controls.
- [x] Prove additive migration from 0017 and a clean install, narrow runtime grants, target-bound operator admission, tombstones, revocation and deletion. [Upgrade evidence](evidence/upgrade.md) · [Deletion fulfillment](evidence/deletion.md)
- [x] Exercise dump recovery, point-in-time replay and identity reconciliation using synthetic records. [Recovery proof](evidence/recovery.md)
- [x] Configure a separate invitation-only WorkOS staging project and native callback. Create and verify one controlled email/password account. Confirm actual session refresh and one-match recovery with the local Worker. Deploy and smoke-test a separate closed staging Worker. [Scope of the proofs](evidence/successor.md)

## Before the first pilot invitation

- [ ] Configure a reviewed managed staging branch, migration operator, restricted runtime login, cache-disabled Hyperdrive and the WorkOS signing secret. Confirm the real version, served origin and health before enabling lifecycle processing.
- [ ] Prove the invitation journey, authenticated access before and after explicit admission, two-account isolation, genuine signed lifecycle delivery, deletion fulfillment and write-disabled fallback. The administrator-created sandbox user does not exercise an invitation email.
- [ ] Prove managed backup and point-in-time recovery including the identity changes, receipt reconciliation and loss interval after the restore point. Keep the restored target isolated until verified.
- [ ] Verify a signed iPhone 15 Pro Max and Apple Watch Series 9 (45 mm) under interruption, account switch and replay.
- [ ] Record the effective release and fallback. Admit only the invited 5–10 referees, observe at least 48 hours including actual match traffic, and review errors, backlog age, loss or duplication and restore capability before expansion.
