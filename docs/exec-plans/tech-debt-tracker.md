# Tech Debt Tracker

Track non-trivial debt that should be planned into `docs/exec-plans/active` when prioritized.

| ID | Area | Debt Item | Impact | Owner | Priority (P0-P3) | Opened | Target | Status | Linked Plan |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| TD-001 | Docs | Backfill architecture decision records for historical watch timer refactors | Medium | Unassigned | P2 | 2026-02-24 | TBD | Open | TBD |
| TD-002 | WorkOS pilot | Prove invitation, signed lifecycle delivery and write-disabled fallback with the actual restricted role and Hyperdrive | Access and erasure | Release operator | P0 | 2026-12-29 | Before pilot | Open | [Release](active/backend-simplification/TASK_04_release.md) |
| TD-003 | Recovery | Measure managed restore and reconcile off-primary identity evidence and post-backup match receipts | Acknowledged match loss or revoked access restored | Release operator | P0 | 2026-12-29 | Before pilot | Open | [Recovery](active/backend-simplification/evidence/recovery.md) |
| TD-004 | Physical devices | Verify interruption, haptics, durable file transfer and owner changes on the signed iPhone and Watch | Offline results | Apple release lead | P0 | 2026-12-29 | Before pilot | Open | [Handoff](active/backend-simplification/evidence/watch-handoff.md) |
| TD-005 | Legacy infrastructure | Reconcile remaining queue, D1 and predecessor dependencies and retire only after retention and fallback review | Cost and old credentials | Release operator | P1 | 2026-12-29 | After fallback window | Open | [Retirement](active/backend-simplification/TASK_06_ledger.md) |
| TD-006 | Collections | Evaluate compare-and-set edits for concurrent writes from multiple devices. Library rows and fixtures currently use server write order. | A later edit can overwrite another device’s change | Sync maintainer | P2 | 2026-12-29 | Before multi-device editing is promoted | Open | [Evidence](active/backend-simplification/evidence/successor.md) |
