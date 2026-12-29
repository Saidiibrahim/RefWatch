# Match and assessment integrity

The successor stores a completed result on the phone before attempting an upload. SwiftData retains the operation UUID, request and last acknowledged version across restart. An edit waits for any outstanding receipt and uses a new operation UUID with the previous server version. The API checks a successful receipt before validating mutable fixture and roster references. It replays receipts after the former 24-hour expiry, recognizes the original request hash format, and rejects changed content under a reused operation UUID.

The iOS upload and pull paths both retain the scheduled match UUID. The API reads a match and its children from one database snapshot. New event rows have an explicit sequence, so two substitutions at the same time retain their capture order. Historical rows without a sequence use their timestamp and UUID for consistent ordering. An edit may retain a historical reference to an owned fixture, team or venue that was deleted later. A new reference still requires a live record, and the iOS decoder respects cleared roster foreign keys. A cached draft can still hold a roster UUID after that relationship has been cleared on the server. Its rejected edit stays on the phone. The app does not substitute another player.

An explicit delete hides the local result and persists the need for a remote DELETE across interruption. Migration 0022 records an owner-scoped delete even when that match has yet to reach the server. A later upload from that owner cannot recreate it. A delete by another owner cannot block a create. Pulled tombstones are retained on the phone, including on a fresh install, so a delayed watch delivery cannot reinsert an already deleted result. A local unsent result that conflicts with a confirmed server deletion is kept in SwiftData for recovery and omitted from ordinary history. This change does not add a recovery editor.

Deleting a match also tombstones its assessment in the same database transaction. An assessment write locks the live parent row before writing. The cascade and the conditional assessment update preserve version order if an assessment moves while its former parent is being deleted. The phone applies assessment tombstones using an inclusive collection cursor. Assessments remain online-first. Current iOS sends the version visible when the editor opened. An intentional re-add quotes the deleted version. Older callers may still make active edits without a base version and may create a new assessment. They need an explicit tombstone version to re-add one.

## Evidence

- iPhone 17e simulator, 29 December 2026. The first focused suite passed 12 tests. It reopened the SwiftData file after a lost acknowledgement and produced two identical 3,790-byte upload bodies. The captured [successor request](../../../../../api/integration/fixtures/refwatch-scheduled-successor.json) uses a synthetic account and fixture, a null base version, and the event order ending in 1, 2, 4, 3. Existing Phase 01 payloads remain unchanged.
- A disposable PostgreSQL route exercise passed four match cases covering first upload before the schedule exists, concurrent receipt claims, account isolation, stale version checks, transaction rollback on a failed event insert, later replay after reference removal and match deletion, and the original receipt hash format. A separate case passed for an older database timestamp with microseconds and event rows without an explicit sequence.
- The maintained [assessment lifecycle tests](../../../../../api/integration/match-assessment-lifecycle.database.test.ts) passed six cases in a separate database in the disposable cluster. They cover late first ingest, owner-scoped deletion intent, historical fixture linkage, both orderings of parent deletion and assessment writes, stale assessment moves, and the version needed to re-add an assessment after deletion.
- Backend contract and event-reference validation passed 15 tests. The shared application and Node host also passed TypeScript checks without Cloudflare binding types.
- The final iPhone 17e run passed all 16 selected tests, covering 15 match and journal cases and the short-line streaming transport test. It checked recovery across store reopen, queue pause, stale-session export rejection, account ID removal from the exported JSON, and preservation of the original snapshot and pending upload.

The simulator and isolated Postgres checks exercise synthetic accounts. Production Hyperdrive, WorkOS delivery and the target iPhone and Apple Watch pairing are tracked separately in [the release work package](../TASK_04_release.md).

## Final save retry

After an unsuccessful final save, iPhone keeps the full-time sheet open with Retry Save. The timer and action controls are unavailable while the frozen completion is pending. The shared match model rejects late scoring, event, undo and timer actions so they cannot drift from the saved completion. On reentry, the pending snapshot still opens the retry screen. The existing watch resume route sends full-time sessions to the Watch Retry Save screen.

The seven focused Swift package persistence tests passed. The failure-and-restore regression attempts late scoring, cards, substitutions, undo and timer actions before retrying, then checks that one unchanged completion reaches history and connectivity.

## On-device recovery for sync conflicts

**Reviewed and implemented.** Saved for Recovery appears in History above the normal list when this account has a version conflict, a mismatched receipt or a local result removed online. Its detail shows the team names, score, match date and reason. History displays each match once. A saved copy remains in this section after restart, even when a server deletion removed it from ordinary history.

The existing completed-match record stores the conflict reason next to its untouched snapshot and any pending operation. Version and receipt conflicts stay out of automatic and manual retry. A confirmed remote deletion keeps the local snapshot when it contains unsent changes. Recovery rendering and export require the exact owner and account session. The recovery view does not submit the preserved copy as another completed result.

The saved copy has a read-only detail with its local score, event count, date and recovery instructions. Export Saved Copy uses the iPhone Files dialog and a JSON snapshot with the account ID omitted. The dialog explains that recorded player information is included and that the chosen destination may sync outside RefWatch. Export and cancellation leave the original copy in RefWatch. For removal online, the saved copy remains accessible from History. Wipe Local Data keeps recovery copies and discloses that in the confirmation.

A future Use Server Copy action would fetch the exact owner-scoped match, present its current server version, and check both that version and the local draft again before changing anything. It would preserve recovery bytes and update the visible match in one SwiftData commit. This action needs a separate reusable recovery copy and confirmation flow. The pilot source keeps recovery copies read-only.

Acceptance requires a version conflict to survive restart and manual sync without another upload, a remotely deleted unsent result to appear in Saved for Recovery, another account to be unable to list or export it, and the exported file to decode to the same result and events with no account ID. History and export use the system list and Files dialog.

Independent review confirmed the durable delete and conflict handling. The privacy follow-up required the summary list and detail to check the exact presentation session, even if navigation remains mounted. Both now check the session before rendering, and the detail clears an open exporter when that session changes.

## Edits during upload, 29 December 2026

During [PR 37](https://github.com/Saidiibrahim/RefWatch/pull/37), `ios_auth_review` found that a phone awaiting an upload receipt could skip a newer edit from another device. The [regression test](../../../../../RefWatchiOSTests/BackendCollectionCursorTests.swift) holds the receipt, returns the edit and a second match 16 minutes later, then releases the receipt. Before the fix, the 15-minute overlap left the next request one minute past the edit.

The phone now remembers the earliest newer edit it deferred for a pending upload. After the receipt arrives, the next incremental pull applies that edit without a relaunch or another upload. The cursor then advances to the newest match. A saved recovery copy retains its draft and pending upload without blocking progress. A remote deletion still takes effect immediately. This protects edits the phone has already seen in a response.

The [deletion adapter test](../../../../../RefWatchiOSTests/BackendAPIClientTests.swift) also verified the existing behavior for a lost acknowledgement. The match service accepts the API's exact `404 not_found` response. An unfamiliar 404 or a 503 still reaches the retry queue.

## Final checks, 29 December 2026

The complete phone suite includes [owner and draft recovery](../../../../../RefWatchiOSTests/BackendCollectionCursorTests.swift), [in-flight writes](../../../../../RefWatchiOSTests/CollectionWriteSafetyTests.swift), [queue error handling](../../../../../RefWatchiOSTests/CollectionSyncQueueTests.swift) and [Watch inbox replay](../../../../../RefWatchiOSTests/IOSWatchMatchInboxTests.swift). It exercises recovery export without changing the draft, a delete after a lost acknowledgement, another owner opening the store, an edit during upload, a replacement during deletion and a late receipt after signing out. On a failed save, a local removal and its pending intent roll back together. A pending fixture with a missing reference can retry after the library upload. Other permanent denials wait for a correction or manual retry.

The [sandbox account exercise](successor.md#what-a-referee-can-do) verifies an authenticated write interruption, restart and eventual recovery on the bundled local Worker. A separate workerd HTTP suite uses synthetic tokens to test duplicates and account isolation. [Managed and paired-device tests](../../../../references/refwatch-release.md) are still required before inviting users.
