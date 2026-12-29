import Foundation
import Testing
import RefWatchCore
@testable import RefWatch_Watch_App

@MainActor
struct PersistedActiveMatchSessionStoreTests {
  @Test
  func load_whenUpgradingAnUnfinishedMatch_migratesLegacyDefaultsToTheRecoveryFile() throws {
    let suiteName = "RefWatch.WatchTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
    defer {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: directory)
    }
    let store = PersistedActiveMatchSessionStore(suiteName: suiteName, directory: directory)
    let match = MatchViewModel(history: InMemoryHistoryStore(), activeMatchSessionStore: store)
    match.createMatch()
    match.startMatch()
    let original = try #require(try store.load())
    var legacy = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    legacy["schemaVersion"] = 3
    legacy.removeValue(forKey: "pendingCompletion")
    legacy.removeValue(forKey: "completedMatchOwnerID")
    try store.clear()
    let legacyKey = "active_match_session_snapshot_v1"
    defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: legacyKey)

    let reloaded = PersistedActiveMatchSessionStore(suiteName: suiteName, directory: directory)
    let restored = try #require(try reloaded.load())
    #expect(restored.match.id == original.match.id)
    #expect(restored.pendingCompletion == nil)
    #expect(defaults.data(forKey: legacyKey) == nil)
    #expect(try reloaded.load()?.match.id == restored.match.id)
  }

  @Test
  func restorePersistedSession_whenHalftimeCueWasAlreadyRequested_doesNotReplayCue() throws {
    let suiteName = "RefWatch.WatchTests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
    let store = PersistedActiveMatchSessionStore(suiteName: suiteName, directory: directory)
    defer {
      try? FileManager.default.removeItem(at: directory)
      UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    let snapshot = ActiveMatchSessionSnapshot(
      match: Match(duration: 2, numberOfPeriods: 2, halfTimeLength: 1),
      currentPeriod: 1,
      isMatchInProgress: false,
      isHalfTime: true,
      isPaused: false,
      waitingForMatchStart: false,
      waitingForHalfTimeStart: false,
      waitingForSecondHalfStart: false,
      waitingForET1Start: false,
      waitingForET2Start: false,
      waitingForPenaltiesStart: false,
      pendingPeriodBoundaryDecision: nil,
      isFullTime: false,
      matchCompleted: false,
      displayState: ActiveMatchDisplayState(
        matchTime: "45:00",
        periodTime: "45:00",
        periodTimeRemaining: "00:00",
        halfTimeRemaining: "00:00",
        halfTimeElapsed: "00:02",
        formattedStoppageTime: "00:00"),
      isInStoppage: false,
      homeTeamKickingOff: true,
      homeTeamKickingOffET1: nil,
      matchEvents: [],
      penaltyState: PenaltyShootoutSnapshot(),
      timerState: TimerManager.PersistenceState(
        halfTimeStartTime: Date().addingTimeInterval(-2),
        didRequestHalftimeDurationCue: true),
      penaltyStartEventLogged: false)

    try store.save(snapshot)
    #expect(try store.load()?.timerState.didRequestHalftimeDurationCue == true)

    let lifecycleHaptics = MatchLifecycleHapticsSpy()
    let restored = MatchViewModel(
      history: InMemoryHistoryStore(),
      penaltyManager: PenaltyManager(),
      haptics: NoopHaptics(),
      lifecycleHaptics: lifecycleHaptics,
      connectivity: nil,
      backgroundRuntimeManager: nil,
      activeMatchSessionStore: store)

    #expect(restored.restorePersistedActiveMatchSessionIfAvailable())
    #expect(restored.isHalfTime)
    #expect(lifecycleHaptics.playedCues.isEmpty)
  }
}

private final class MatchLifecycleHapticsSpy: MatchLifecycleHapticsProviding {
  private(set) var playedCues: [MatchLifecycleHapticCue] = []

  func play(_ cue: MatchLifecycleHapticCue) {
    self.playedCues.append(cue)
  }

  func cancelPendingPlayback() {}
}
