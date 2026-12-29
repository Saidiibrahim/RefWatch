# iOS Architecture

## Entry Points
- `RefWatchiOSApp` bootstraps the iOS experience.
- `MainTabView` provides navigation across Matches, Trends, Assistant, and Settings.
- `AppRouter` tracks selection of the active tab.

## Platform Core
- `DesignSystem/Theme` centralizes typography, colors, and reusable components.
- `Platform` adapters implement watch-shared protocols, e.g.:
  - `IOSHaptics` for tactile feedback.
  - `IOSWatchMatchInbox` receives completed results routed through WatchConnectivity.
  - `AuthenticationProviding`, `AuthStateProviding`, and `SessionTokenProviding` keep authentication behind protocols. The successor uses `WorkOSAuthController`.
  - `BackendAPIClient` attaches a bearer token for the active account and provides typed JSON and streaming transport to the Worker.
  - `BackendReferenceCatalogService` reads the global team and competition catalog through authenticated Worker routes.
  - Remote sync contracts, repositories, and backlogs live under `Core/Platform/Backend/Sync/`. Legacy ownership-field aliases remain in persisted and wire contracts.
  - `AssistantProviding` and `MatchSheetImportProviding` keep feature code independent of the server transport.

## Feature Modules
- `Matches` covers upcoming fixtures, setup, active sessions, history and recovery. `MatchViewModel.hasMatchToResume` protects unfinished play. The hub resumes the live model and only restores a persisted snapshot when no match is in memory. Setup also checks before creating a new match.
- `Library` manages teams and their rosters, competitions and venues.
- `Trends`: analytics and performance insights.
- `Assistant`: iOS-only multimodal chat, attachment drafting, and streamed AI responses.
- `Settings`: account management and device preferences.

## Offline edits

[CollectionSyncQueue](../../../RefWatchiOS/Core/Platform/Backend/Sync/CollectionSyncQueue.swift) coordinates a finite batch per account and collection. [CollectionSyncStore](../../../RefWatchiOS/Core/Platform/Backend/Sync/CollectionSyncStore.swift) persists edits and dirty state, rolling back failed transactions. The queue handles teams, venues, competitions and schedules. Match uploads have a separate operation key and immutable request body.

Each local delete saves a [pending deletion](../../../RefWatchiOS/Core/Persistence/SwiftData/PendingCollectionDeletion.swift) together with the change. The next refresh rebuilds the queue. Receipts must still match the owner, record and in-flight edit. Switching accounts cancels that queue permanently. Signed-out data stays in the original account store.

## Completed match recovery

The iPhone stores matches in an account-specific SwiftData container. It saves the request and operation ID before sending a result and retains the last acknowledged version. A confirmed version conflict, receipt mismatch or remote deletion can place a local copy into recovery. The saved snapshot stays in its original record and uploads pause across restart. A remote tombstone can hide an ordinary result while keeping an unsent copy available in History.

Recovery summaries and the export action require the same account and session generation that opened the view. RefWatch passes a snapshot copy to the system Files exporter after removing its owner ID. The copy contains the recorded match information. The original snapshot and upload metadata stay in SwiftData. Files exports belong to the destination the referee selects and are outside RefWatch's account deletion workflow.

## Scheduled Match Sheets
- iPhone owns creation and editing of scheduled match sheets for upcoming fixtures. `Backend/Sync/ScheduleRemoteContract.swift` defines the repository boundary. [HTTP schedule adapter](../../../RefWatchiOS/Core/Platform/Backend/BackendScheduleAPI.swift)
- `UpcomingMatchEditorView` is the scheduling surface that keeps home/away team names as free-text schedule data, offers optional Teams library/catalog autofill for the visible name only, and owns all per-side match-sheet actions.
- Saving the upcoming match is valid without any match sheets. Each side is prepared independently at the save boundary: complete sides persist as internal `ready`, incomplete or empty sides persist as internal `draft`.
- Newly saved schedules may still persist explicit home/away sheet shells internally so legacy no-sheet schedules remain distinguishable from schedules authored under the new model.
- Existing schedules need a dedicated pre-kickoff edit route back into `UpcomingMatchEditorView`; the schedule editor, not match setup, owns official match-sheet authoring.
- `MatchSheetEditorView` edits schedule-owned manual/ad hoc entries plus imported drafts. It preserves existing `sourceTeamId` / `sourceTeamName` already stored on a sheet, but it does not reseed or rewrite sheet provenance from local `TeamRecord` selection.
- Upcoming-match Teams library/catalog autofill does not reintroduce `TeamRecord` editor state. It uses the app’s existing Teams library/catalog flow, updates only `homeName` / `awayName`, and leaves existing stored `homeTeamId` / `awayTeamId` and imported `sourceTeamId` / `sourceTeamName` as preserved pass-through data on edit.
- iPhone keeps the internal `draft` / `ready` state out of the visible schedule-owned UI:
  - `UpcomingMatchEditorView` shows optional per-side count summaries only when a side has entries
  - each side exposes `Add Manually` or `Edit`, `Import Screenshots` or `Replace from Screenshots`, and `Remove Sheet` when that side has saved entries
  - `MatchSheetEditorView` shows participant sections plus import warnings/review state only; it does not surface `State`, `Mark Ready`, or `Mark Draft` controls
- Schedule persistence/sync owns the frozen sheet boundary:
  - local SwiftData schedule records store home/away sheet blobs
  - the backend `scheduled_matches` rows store additive JSON sheet columns in PlanetScale Postgres
  - aggregate snapshot export ships the frozen sheets to watch
- iPhone is responsible for freezing the scheduled sheets onto the live `Match` before kickoff so later library edits do not rewrite in-progress participant choices.
- This freeze guarantee applies when the schedule carries match-sheet data; legacy no-sheet schedules still rely on the older backward-compatible library lookup path on watch.
- When kickoff starts from a scheduled fixture, the live match must preserve the schedule's home/away team identity alongside the frozen match sheets; changing teams requires going back through the schedule editor first.
- Watch remains a consumer of the synced frozen schedule data; it does not author official match sheets.
- The assistant surface is not shared to watchOS; keep all assistant network and Photos attachment handling inside the iOS target.
- The iOS client treats the WorkOS subject and internal app-user ID as different identifiers. Only the API resolves the verified WorkOS session to an authoritative owner.
- Screenshot import for upcoming matches is iPhone-only as well. `UpcomingMatchEditorView` owns the multi-image Photos picker, transient parse state, and final save boundary, while `MatchSheetEditorView` is reused as the review surface for imported drafts before they replace the selected side inside the parent editor state.
- The import flow should reuse the assistant's image-normalization approach, but it must not reuse the assistant chat history or streaming response contract.

## Shared Code Consumption
- Most domain models originate in watch feature modules and are shared via target membership.
- Services like `MatchHistoryService` are reused directly on iOS when platform adapters satisfy the dependencies.

## Testing Notes
- Unit tests should exercise shared services inside the iOS context where behavior diverges (e.g., networking).
- Snapshot/UI tests can validate tab navigation once the UI test target is configured.
- Backend tests must prove bearer attachment, error mapping and repository behavior with non-UUID WorkOS subjects. Worker tests prove tenant isolation independently.
