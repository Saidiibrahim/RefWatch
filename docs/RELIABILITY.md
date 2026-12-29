# Reliability

Preserve a referee’s work across interruptions. Keep timing and recovery local to Apple Watch. Prove cloud behavior with recoverable synthetic records before inviting referees to trust it.

## Completion, transfer, and sync

- Save the final result and event order in a recoverable checkpoint before clearing the active match. A failed save keeps the same result available for retry.
- Retain the account-bound transfer on the watch until the iPhone confirms a durable local save. An interrupted or repeated transfer keeps its result ID and original owner. An unassigned result stays in watch history.
- Save the phone’s cloud upload payload and idempotency key before submitting. Preserve the scheduled fixture link and full event list. Replay can return the original receipt after later edits or a deletion. A genuine version conflict pauses the upload and keeps the draft accessible in History.
- Write match, periods, events, metrics, and receipt atomically. Handle out-of-order deletes with owner-scoped tombstones. When an existing roster member is gone, preserve recorded event details and keep any unresolved draft for recovery.
- Use inclusive `updated_at >= updatedAfter` collection reads. After first launch or restart, start at the Unix epoch. Advance the cursor after successful pulls, overlap later pulls by 15 minutes, and apply strictly newer changes without overwriting dirty rows. Review the cursor strategy before introducing writes that can span the overlap window.
- Save library and fixture deletes in the same SwiftData transaction as the local change. Process ready deletes before uploads. Use bounded backoff for transient failures and for a fixture waiting on an outstanding library upload. Pause permanent failures for correction or manual retry. Ignore superseded receipts, invalid ownership and old sessions. A dirty row prevents cursor advancement past a skipped update.
- Serialize each entity mutation and set its version to at least a millisecond after the prior version. An operator revocation or erasure request fences product writes for that account.

[Match integrity](exec-plans/active/backend-simplification/evidence/match-integrity.md) · [Watch handoff](exec-plans/active/backend-simplification/evidence/watch-handoff.md)

## Serving and recovery

- Monitor sync backlog age, match receipt conflicts, authentication and webhook failures, database connection pressure, and AI upstream failures during staging and pilot observation.
- `/health` identifies the serving build. `/health/ready` verifies the database and WorkOS activation and reports the access mode. A compatible read-only fallback keeps lifecycle processing enabled and returns retryable errors for product mutations. If identity lifecycle events are fenced, authenticated API access also closes.
- The local dump/restore rehearsal preserved backed-up matches and replayed known operations. The separate point-in-time rehearsal recovered an acknowledged edit and identity changes from archived WAL with the original database stopped. The chosen restore point determines which later writes survive.
- Before admitting real matches, recover a managed PlanetScale backup onto an isolated branch. Measure elapsed recovery time and the latest proved recovery point. Reconcile original account IDs, revocations, deletion requests and completions, and WorkOS lifecycle events against authoritative evidence before reopening reads. Reopen writes after checking acknowledged matches and outstanding retries.
- Verify the signed iPhone 15 Pro Max and paired Apple Watch Series 9 (45 mm) through completion, disconnect, relaunch, retry, and account switching. Simulator results cover app behavior. Physical evidence covers background transport and signed configuration.
- Keep one WorkOS-compatible fallback. Keep retained data and receipts while recovering. Retire old execution tooling in source, and verify provider resource retirement as a separate operation after the recovery proof.

[Local recovery evidence](exec-plans/active/backend-simplification/evidence/recovery.md) · [Pilot release procedure](references/refwatch-release.md) · [Retirement inventory](exec-plans/active/backend-simplification/evidence/retirement.md)
