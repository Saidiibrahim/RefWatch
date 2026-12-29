# Local recovery rehearsal

The recovery test ran on disposable PostgreSQL 18.7 with the checked-in migrations through 0022. The test created a source and a separate restore database on one loopback cluster, used the runtime grant template for the mounted Hono API, and signed fixture sessions and lifecycle events with local test material. Run it with `cd api && npm run test:db`. [Recovery test](../../../../../api/integration/recovery.database.test.ts)

| Step | Observed result |
| --- | --- |
| Backed up a committed match using `pg_dump` and restored the archive with `pg_restore` in a single transaction | The restored database was distinct from the source. The read-only API retained the account UUID, the reference catalog, the match and fixture IDs, and the Swift fixture's event order. Replaying the pre-backup operation after resumption returned its original receipt. |
| Changed the source after the backup | Both an acknowledged upload and an upload with a deliberately discarded response committed. The backup contained neither. The source also had an operator revocation, an accepted account-deletion request, and two WorkOS deletion receipts covering an admitted account and an unadmitted subject. |
| Reconciled identity with the restored API closed | Protected reads, product writes and webhook writes were fenced. The fixture copied scoped identity state and receipts from the still-available source in one transaction. On read-only fallback, the revoked and removed users received `403`, the pending account returned its original deletion-request time, and the unadmitted tombstoned subject could not be provisioned. Replaying the two deletion events was safe. |
| Applied the separate capture-trigger contraction and resumed | The compatible API still served the backup match. The two later matches replayed using the same bodies and idempotency keys. Each recovered match had one row and a stable receipt on repeat. All three request hashes matched the source, and ordinary writes produced zero outbox events. |

The initial four-file database suite passed 15 cases including this recovery scenario. The [final verification](successor.md#repeatable-checks) covers 21 database cases in seven files and both TypeScript builds, including the runtime boundary check.

A focused run took 200 ms to dump the small fixture, 407 ms to restore it and 688 ms from the start of restore through identity reconciliation, capture contraction and replay verification. These timings come from a single loopback run.

For a real incident, keep the target closed to every caller while reconciling the chosen recovery point with authoritative WorkOS lifecycle history, RefWatch revocations and outstanding deletion requests. The fixture can copy exact rows because both databases remain available. If the source is unavailable, use authoritative WorkOS history and independently retained records for operator changes and accepted deletion requests. Confirm account denials before enabling authenticated reads. Enable product writes only after the team has accounted for affected match data. The example recovers later matches from preserved client payloads and operation keys. An acknowledged result whose payload is unavailable requires other recovery evidence, such as point-in-time recovery or an export.

Production recovery time and recovery point remain unmeasured. Verify managed backup retention and a provider restore to an isolated target before relying on this procedure for an invited pilot. The loopback run did not exercise provider backup creation, endpoint switching or live WorkOS delivery.

## Point-in-time recovery with the source unavailable

A second PostgreSQL 18.7 rehearsal initialized a separate disposable cluster and took a base backup with `pg_basebackup --wal-method=none`. All tested business changes arrived after the backup. The source produced an archive and a named restore point, then committed one more acknowledged match and archived that WAL too. The test closed both source pools and shut down the source. PostgreSQL on a different loopback port recovered from the backup and archive and reported that it stopped at the named restore point. [PITR test](../../../../../api/integration/pitr.database.test.ts)

- The exact match edit and its version timestamp recovered from WAL. The post-target match and its receipt were absent even though their WAL was available.
- An admitted account retained the app UUID assigned after the base backup. An operator revocation and an accepted deletion request still denied access. The completed deletion preserved its exact receipt and signed WorkOS tombstone, and the erased match and its receipt stayed absent.
- The match whose response was lost was present before replay. An identical retry after resumption returned the original receipt and left the recovered match rows unchanged.
- The base backup took 1,706 ms and recovery to promotion took 241 ms in one small, local run. Those timings cover the database operations on loopback.

The loss interval begins after the confirmed restore point. Keep authenticated access closed if later identity changes or completed deletions cannot be independently accounted for. A later acknowledged match needs its durable payload or a suitable recovery point to be recoverable. The test demonstrates PostgreSQL archive recovery mechanics. Managed recovery point and recovery time objectives still require provider evidence.
