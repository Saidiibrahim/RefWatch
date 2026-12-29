# Shared Services and Protocols

## Match runtime

- `MatchViewModel`, `TimerManager`, and `PenaltyManager` coordinate live timing, period decisions, and penalties in `RefWatchCore`.
- `MatchViewModel` persists a `PendingPeriodBoundaryDecision` before requesting a natural-end cue. The platform adapter owns playback, cancellation, and the acknowledgment surface. Restoring the state does not repeat the foreground-only alert.
- `MatchHistoryService` works with injected persistence and connectivity. Keep platform SDKs behind adapters. `HapticsProviding` and `MatchLifecycleHapticsProviding` express semantic cues.

`MatchViewModel` owns the lifecycle and captures ownership when a fixture is selected or created. It writes a checkpoint containing both the event and updated counters for a goal, card, substitution, kick or Undo. A restarted fixture keeps its owner. Timer callbacks are tied to the relevant period. Returning to the match uses the live state first, then persisted state after a relaunch. [Match timer behavior](../../product-specs/match-timer.md)

## Device and cloud sync

- `ConnectivitySyncProviding` separates match logic from WatchConnectivity. The watch retains the result until an account-qualified receipt confirms a durable iPhone save.
- `AuthenticationProviding` and `AuthStateProviding` express current account state. The iPhone’s WorkOS adapter supplies a session through `SessionTokenProviding`. `AuthenticatedIdentityProviding` resolves the verified subject to the internal owner UUID via `/api/me`.
- iPhone composes an account-specific SwiftData stack and injects remote adapters. Remote contracts, repositories, and offline backlogs live under `RefWatchiOS/Core/Platform/Backend/Sync/`. The existing `ownerSupabaseId` persisted and wire field remains for compatibility.
- `BackendAPIClient` handles HTTP transport. Hono owns server authorization and Drizzle queries. The Watch runtime can record matches without a backend session.

## iPhone-only services

`AssistantProviding` and `MatchSheetImportProviding` give iPhone features a testable boundary for server-backed AI. The former streams a chat response and the latter returns a structured match sheet. Both use the account-aware backend transport. [Responses integration](../../references/openai_responses_api.md)

Use fakes for timing, persistence, lifecycle cues, and account or transport transitions. Verify tactile cues and paired background delivery on physical Apple Watch and iPhone. [Testing strategy](../../references/testing/strategy.md)
