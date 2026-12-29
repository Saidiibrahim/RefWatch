# Testing Strategy

## What to exercise

- Cover Watch timing, stoppage time, penalties, and natural period boundaries in shared Swift tests. Assert the order of pending boundary decision, lifecycle cue, and explicit period end. Use semantic haptic spies and fake schedulers for cancellation, deduplication, relaunch, and acknowledgment.
- Exercise failed final saves, result and owner preservation, same-ID retry, and restart. Verify that the watch retains pending delivery until the phone acknowledges a durable save. Test delayed delivery after edits or deletion and reject cross-account replay.
- On iPhone, cover a single accessible **Sign In** action, invitation and pairing copy, cancellation and retry, invalidated sessions, offline continuity, account switching, and account deletion. Include a large Dynamic Type setting.
- Cover photo attachment handling, incremental assistant SSE and cancellation, and non-streaming match-sheet parsing with synthetic fixtures. Test fresh install, upgrade, least-privilege SQL, lifecycle delivery, tombstones, transactional matching, and recovery on disposable PostgreSQL.

- Test regular-time penalties and extra-time penalties. Verify who kicks next after closing and reopening the sheet, a return to Matches, double tap, swap, Undo, sudden death and explicit completion. Check one saved result. Cancel and confirm Watch discard separately.
- Interrupt collection edits and deletes during a request. Reopen the on-disk store, retry a missing schedule reference, check rejection of stale or mismatched receipts and quit the originating account before the callback returns.

## Local runs

From the repository root:

```bash
swift test --package-path RefWatchCore
swift test --package-path RefWorkoutCore
(cd api && npm ci && npm run check)
```

Use Xcode’s **RefWatchiOS** and **RefWatch Watch App** schemes for app tests. Select an installed runtime with `xcrun simctl list devices available` and record the destination and skips from each result bundle. An ad-hoc signed iPhone simulator build supports the Keychain path. [Running the apps](../getting-started/running.md)

The [API workflow](../../../.github/workflows/api.yml) checks the shared Hono routes on loopback Node and local Workers with generated WorkOS sessions and synthetic AI responses. PostgreSQL 18 is the verified local version. Use `npm run test:db` from `api/` for schema, restore, and database-specific contracts. [API commands](../../../api/README.md)

## Pull request review

The [Claude review job](../../../.github/workflows/claude-code-review.yml) runs on ready, same-repository pull requests from owners, members and collaborators. It prepares a file list and patch locally so large changes can be reviewed without fetching a truncated diff. Claude can read the checkout and post feedback. The job has no permission to push code.

Keep `CLAUDE_CODE_OAUTH_TOKEN` in the `claude-review` GitHub Actions environment. Restrict that environment to `refs/pull/*/merge`. Renew the token through the [official subscription flow](https://code.claude.com/docs/en/authentication#generate-a-long-lived-token) and update that environment secret only. The separate mention workflow reads the repository secret. Verify that the check passes on the latest commit and the completed review reports findings or explicitly clears the change. A progress comment alone leaves the review unverified.

## Secret scanning

The [secret scan](../../../.github/workflows/secret-scan.yml) checks the full `base..head` range of a pull request and `before..after` for a branch push. It uses the event commit IDs because the first page of the GitHub commits API missed the end of a large pull request. The job verifies the Gitleaks 8.30.1 archive checksum and redacts findings.

Git walks all parent links in the range. For two-parent merges, it compares the recorded merge with Git's automatic result. This checks manual edits while keeping changes from each branch attached to the original commit. If any merge has more than two parents, Git compares merge commits to their first parent and still walks all branches.

For a new branch or a force push whose old tip is unavailable, the comparison starts at the default branch. If the default branch itself has no previous tip available, the scan covers all history reachable from the new tip. An empty range still checks the tip patch. Deleting a branch has no new commit to scan. Missing expected commits fail the job.

Compare the logged range and its commit count with the scanner output. Gitleaks can report fewer commits for deletion-only changes, empty commits or automatic merges with no added lines. To repeat a PR check locally with current refs, use the merge mode printed by the job, normally `gitleaks git --redact=100 --log-opts="--diff-merges=remerge origin/main..HEAD" .`. Keep any finding details private.

## Verification matrix

| Surface | Verified environment | Pilot evidence still needed |
| --- | --- | --- |
| iPhone | Xcode 27.3 with Swift 6.4.4 and iOS 27.0 simulator. The iPhone 17e covered account, storage, match, and streaming regressions. A dedicated iPhone 15 Pro Max simulator completed hosted email/password sign-in, email verification, native callback, restoration, retry and sign-out against the disposable local Worker. | Use signed iPhone 15 Pro Max and a staging invite to complete password setup, native callback, and RefWatch admission. Exercise account switching, deletion, and an authenticated image request. |
| Apple Watch | Apple Watch Series 9 (45 mm) and Series 12 simulators with watchOS 27.0 covered completion and relaunch-to-retry. Series 9 covered order swaps, sudden death, Undo after a decision and confirmed discard. | Confirm tactile cues and background transfer on signed Apple Watch Series 9 (45 mm) paired with the target iPhone. Exercise offline completion, reconnection, and one account-qualified receipt. |
| API and database | Local Node 26 and workerd used the same HTTP scenarios. Disposable PostgreSQL 18 covered migrations, exact-target provisioning, deletion and two forms of recovery. | Verify managed Hyperdrive and WorkOS delivery, and measure PlanetScale recovery before admitting live pilot data. |

[Implementation evidence](../../exec-plans/active/backend-simplification/evidence/successor.md) · [Phase 01 environment](../../exec-plans/active/backend-simplification/evidence/phase-01.md) · [Watch handoff evidence](../../exec-plans/active/backend-simplification/evidence/watch-handoff.md) · [Sign-in UI regression tests](../../../RefWatchiOSUITests/SignedOutGateUITests.swift) · [Release and acceptance](../refwatch-release.md)

Use behavior-oriented test names such as `test<Action>_when<Context>_does<Outcome>()`. Record the source revision, toolchain, test destination, skips, and failures. Attach sanitized result bundles or UI screenshots when useful. Keep credentials, player details, and raw third-party responses out of shared evidence.
