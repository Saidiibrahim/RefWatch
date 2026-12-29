# Recovering a completed match

Candidate implementation for Phase 03. The mechanism applies to locally completed matches on both platforms. Phone delivery and account isolation also require the updated iPhone companion.

## Local completion and delivery

- The watch atomically persists the final result with its completion ID, timestamp, owner and events before saving history. A failed save leaves the full-time screen available. Retry reloads the same result after relaunch once that checkpoint reaches storage. If the checkpoint also fails, the open screen retains the result while the referee retries. Existing unfinished-match snapshots migrate from the original preferences file.
- The watch keeps a copy in its local history and queues an account-bound file for background transfer. The phone stages the file while the SDK transfer URL is available and saves it only under the verified RefWatch account. A saved receipt goes back to the watch after local persistence. The phone's cloud upload has its own retry queue.
- A repeated transfer cannot replace an existing phone edit or revive a tombstone. A missing receipt allows replay with the same result ID. Watch and phone pending files survive restarts.
- While an owner and match ID are pending, the Watch keeps the first frozen completion. The [outbox regression](../../../../../RefWatchWatchOSTests/WatchConnectivitySyncClientTests.swift) enqueues a second score under the same key, reopens the queue and reads back the original score. Only the corresponding phone acknowledgement removes the pending file.
- Each empty `.saved` file records that the phone handled one owner and match. It saved the result, found an existing copy or recognized a prior deletion. Cloud upload has its own receipt. The Watch can retry after a long offline period or a relaunch, and system transfers can arrive late. Keep these markers until delivery has a proven time limit or another durable check covers every replay.
- The phone updates a present, owned fixture from the committed result before issuing its receipt. A failed fixture save retries from current history without overwriting later edits. If the fixture is missing locally, account-scoped reconciliation can use the saved result when the fixture arrives. Canceled fixtures are preserved.
- A match created without a known paired account remains in local watch history. Legacy phone payloads stay in the local quarantine for recovery. They cannot automatically join the next account. The candidate has no interface for claiming quarantined records.
- A switched account receives its own library snapshot and pending changes. The watch preserves an unfinished result under the original owner. It isolates saved drafts, active-match participant lookup, completed history and phone cache by account. An aggregate library change needs a persistent owner before it can leave the watch. Its phone-side retry keeps the failed change and later queued changes in order.
- The history action **Remove from Watch** removes the watch copy. Durable handoff continues until the phone confirms an existing or newly saved result.

## Local evidence

| Gate | Result |
| --- | --- |
| RefWatchCore Swift package | 115 XCTest cases passed, one existing timer test skipped, plus five Swift Testing cases passed. |
| Finalization regressions | All seven focused Swift package tests passed after the final changes, including two abandon actions followed by a failed save and relaunch. |
| iPhone inbox and aggregate queue | All six `IOSWatchMatchInboxTests` passed on the iPhone 17e simulator. The tests include lost receipts, later edits, a failed fixture save, owner switching and retaining a failed delta's successors. |
| Watch outbox and active snapshot | Targeted tests passed on an Apple Watch Series 12 simulator. Fake transport covered a lost acknowledgment, restart and an account switch. Recovery tests migrated the older preference snapshot and applied an aggregate snapshot received out of order. |
| Watch unit suite | 110 tests passed on the Series 12 simulator after restarting it, with four existing skips. An earlier run under simulator load failed the existing real-time extra-time clock assertion before its first tick. |
| Watch relaunch UI | On the Series 12 simulator, `testLaunchWithPendingFinalSaveOffersRetryThenReturnsToIdle` passed in 9.7 seconds after restarting that simulator. The test used the synthetic `app.refwatch.localproof` bundle prefix and a supplied pending snapshot. |
| Watch match completion UI | The existing `testCreate_Kickoff_Run_EndMatch_Idle` test passed in 129.5 seconds on the restarted Series 12 simulator. It completed both halves, confirmed the result, and verified the return to Start. |
| Physical companion exchange | Pending. The registered iPhone 15 Pro Max was disconnected and no physical Apple Watch Series 9 was available. Background transfer and the signed production bundle remain part of pilot acceptance. |

Apple requires paired devices to exercise actual file transfer. Verify on the iPhone 15 Pro Max and Apple Watch Series 9 before the pilot. On the same account, recover a finalized scheduled match after closing the apps and interrupting the link. Verify its fixture link, event order and receipt. Sign in to a different account while the watch still has the first account's pending result, then return to the original account and confirm a single delivered result. Exercise a match created while the watch has no account context and check that its record stays in watch history. [Apple WatchConnectivity file transfer](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferfile(_:metadata:))

## Final recovery exercises, 29 December 2026

The complete Series 9 (45 mm) simulator run at `5a3ddb6` passed 127 tests with no skips. The [iPhone run](successor.md#repeatable-checks) covers the other side of the exchange with controlled inputs. The simulator UI tests exercise a restored pending save, two regulation halves, a shootout decided early, the reply required in sudden death and undo. The shared package exercises the timer, event order and storage failure paths. [Screens and run scope](successor.md#ui-evidence)

- Resume an active or paused match, a break awaiting a decision, a shootout or an unfinished final save. A scheduled kickoff alone cannot start the live timer. The phone offers **Resume Current Match**. The Watch restores the appropriate playing, break, first-kicker or result view.
- The Watch has one pair of 44-point controls for the active side. Both teams show the same five-round window. Rapid repeat taps cannot count as a kick by the other side or immediately finish a decided shootout. Corrections remain available through undo.
- **Discard match** on the Watch requires confirmation. A failed checkpoint clear leaves all current state in place. The same failure blocks phone reset and prevents a new kickoff from replacing the old result. The retry test checks that clearing succeeds when storage recovers.
- Retain an unfinished match's original owner through account changes, including a nil owner. Suppress companion sends until the Watch is paired and the app is installed. Physical background queue delivery and tactile cues remain open.

Xcode 27.3 consistently removed two redundant `BlueprintName` attributes from the Watch scheme’s Run and Profile references. Independent review and an XML comparison confirmed that only those attributes changed. The target IDs, product names and container stayed identical. `xcodebuild -showBuildSettings` resolved the correct Watch product in Debug and Release.
