# WorkOS pilot account deletion

The iPhone Settings action confirms the current account, submits `POST /api/me/deletion-request`, and signs out after acceptance. The API returns the first `requestedAt` with HTTP 202, including when the same current account retries a lost response while its deletion is pending. The request closes that account’s protected access. Product data mutations recheck the account inside their transaction, including after waiting on the account lock. A request receipt confirms acceptance. Pilot support checks requests daily, completes standard requests within seven days of the recorded request, and confirms completion through the verified channel. Tell the user if an unresolved dependency delays fulfillment. [Account access](../../../../product-specs/account-access.md) · [Release prerequisites and operating procedure](../../../../references/refwatch-release.md)

## Complete a request

1. Find the pending request on the intended primary. Confirm the app user UUID, exact WorkOS subject, original request timestamp, and target application. Verify the completion contact while still available. Store only the minimum data needed in the restricted support record.
2. Check foreseeable blockers before removing the WorkOS profile. If any AI attachment has a storage pointer, verify removal on its storage account and clear the pointer in a separately reviewed transaction. Identify shared records and any prior exports, support uploads, or capture history that need separate review. The current AI calls use `store: false`. Check upstream retention separately.
3. Remove the exact verified subject in the matching WorkOS application and wait for recorded signed `user.deleted` delivery. The webhook records the event and atomically scrubs the profile. A WorkOS-originated deletion with no RefWatch request still blocks access and leaves a tombstone. Route that case to support for separate verification and cleanup. The operator SQL requires a real request and its exact timestamp.
4. Fence product writes with the compatible WorkOS release and drain all potential writers, including old origins or versions and direct operator sessions. Keep signed lifecycle delivery available until the target has its verified tombstone. Deliberately close authenticated access when lifecycle delivery must be closed, including during restore reconciliation. Confirm no active writes before proceeding.
5. Use an authorized operator connection. Independently verify provider branch metadata along with physical catalog, role, environment, branch ID, and runtime marker. A cloned database can carry its source marker. The runtime role cannot complete a deletion. Run [fulfill-deletion.sql](../../../../../api/operations/fulfill-deletion.sql) inside a fresh transaction. Bind the private target JSON through the operator connection and keep it out of logs, screenshots, source control, and app settings. Read the original `requested_at` as database text to preserve fractional digits.

```sql
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL search_path = pg_catalog, public;
SET LOCAL row_security = off;
SET LOCAL statement_timeout = '10s';
SET LOCAL idle_in_transaction_session_timeout = '30s';
-- Parameterized statement with the private target JSON as $1.
SELECT set_config('refwatch.deletion_target', $1, true) IS NOT NULL;
-- Execute api/operations/fulfill-deletion.sql in this transaction.
-- Roll back immediately if any step fails or the in-transaction counts differ.
COMMIT;
```

The target record requires `database_name`, `operator_role`, `environment`, `branch_id`, `marker`, `client_id`, `issuer`, `user_id` (WorkOS subject), `app_user_id`, `requested_at`, and `deletion_event_id`. The SQL requires a single matching marker, retained signed-event receipt, scrubbed identity, and sealed capture. It takes locks without waiting and stops on lock contention, unexpected foreign keys or triggers, retained capture history, cross-account references, or external storage pointers. Owned records and reviewed dependent rows are deleted in the same transaction as completion. A completed-request replay clears restored owned data and preserves the original completion time.

6. Verify one scrubbed identity, one completed request, and zero directly owned rows in the transaction and then independently on the primary. Bind the approved UUID as `$1`. Referenced child data follow the checked cascade rules. Compare representative unaffected rows and catalog counts. Record the completion time and count-only checks in the restricted record, confirm completion through the verified channel, and resume writes after the checks pass. Leave writes fenced if verification differs.

```sql
SELECT
  (SELECT count(*)
   FROM public.app_users
   WHERE id = $1 AND deleted_at IS NOT NULL AND clerk_user_id IS NULL
     AND num_nonnulls(email, display_name, avatar_url, email_verified, workos_profile_updated_at,
       clerk_profile_updated_at, last_sign_in_at, raw_app_metadata, raw_user_metadata, primary_provider,
       email_confirmed_at) = 0
     AND NOT is_sso_user AND NOT is_anonymous AND provider_list = '{}'::text[]) AS scrubbed_tombstones,
  (SELECT count(*) FROM public.account_deletion_requests WHERE app_user_id = $1 AND completed_at IS NOT NULL) AS completed,
  (SELECT count(*) FROM (
    SELECT 1 FROM public.ai_threads WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.ai_usage_daily WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.idempotency_keys WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.match_deletion_intents WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.match_metrics WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.match_assessments WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.pages WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.matches WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.scheduled_matches WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.teams WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.competitions WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.venues WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.user_devices WHERE user_id = $1
    UNION ALL SELECT 1 FROM public.workout_sessions WHERE owner_id = $1
    UNION ALL SELECT 1 FROM public.workout_presets WHERE created_by = $1
  ) AS owned) AS remaining_owned_rows;
```

## Retention and restore

- Retain the scrubbed identity’s opaque internal UUID, WorkOS application and subject, lifecycle timestamps, signed-body hashes in event receipts, and deletion-request and completion timestamps. These restricted records block re-admission and support recovery. Review retention and scope with the product privacy policy before a wider release.
- The procedure deletes owned cloud rows and related records across matches, assessments, fixtures, library data, pages, workouts, AI, devices, and upload receipts. The verified catalog and unrelated accounts remain. Handle external storage or support records under their own policies.
- The cloud procedure cannot erase an offline iPhone, Watch, or a file exported by the user. Confirm account access is closed on reconnect. Explain how to remove on-device and exported copies where the user controls them.
- Keep the chosen recovery point and later admissions, revocations, deletion requests, completions, and WorkOS tombstones in restricted authoritative records. A managed restore stays closed while reconciling the target with those records. Replay the authenticated tombstones and reapply fulfilled deletions against the restored primary so a pre-erasure backup cannot re-admit an account or revive its data. Keep authenticated access closed if completeness cannot be established. [Recovery rehearsal and managed gates](recovery.md)

## Local proof at `492b98b`

| Check | Result |
| --- | --- |
| Refused targets and conditions | The integration test rejected a forged or missing event, mismatched branch/account/request/event, the runtime role, cross-account links, external pointers, catalog drift, retained capture history, and a concurrent writer. |
| Correct fulfillment | A signed synthetic event scrubbed identity. Fulfillment removed the tested data from all 22 owned tables, preserved unrelated rows and reference data, and blocked re-admission. Redelivery and operator retries preserved the result. |
| Restore and replay | Reapplying completion removed a locally simulated restored record and kept the first receipt timestamp. Local archived-WAL PITR recovered a signed WorkOS tombstone and exact completion with the source stopped. |
| Verification | `npm run test:db` passed 20 tests across seven files at the API commit. TypeScript and the runtime boundary check passed. [Deletion test](../../../../../api/integration/deletion.database.test.ts) · [PITR test](../../../../../api/integration/pitr.database.test.ts) |

Live signed WorkOS delivery, support confirmation and off-database cleanup, managed restore and tombstone reconciliation, and signed-device closure remain pilot acceptance checks. [Current release procedure](../../../../references/refwatch-release.md)
