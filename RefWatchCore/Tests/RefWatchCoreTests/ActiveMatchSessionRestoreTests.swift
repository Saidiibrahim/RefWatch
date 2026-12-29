import XCTest
@testable import RefWatchCore

@MainActor
final class ActiveMatchSessionRestoreTests: XCTestCase {
  func test_restoreRoundTrip_waitingForHalfTimeStart() async throws {
    let store = InMemoryActiveMatchSessionStore()
    let viewModel = self.makeViewModel(store: store)
    viewModel.configureMatch(duration: 90, periods: 2, halfTimeLength: 15, hasExtraTime: false, hasPenalties: false)
    viewModel.createMatch()
    viewModel.startMatch()
    viewModel.matchTime = "45:00"

    viewModel.endCurrentPeriod()

    let restored = self.makeViewModel(store: store)
    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())

    XCTAssertTrue(restored.waitingForHalfTimeStart)
    XCTAssertFalse(restored.isHalfTime)
    XCTAssertEqual(restored.matchTime, "45:00")
  }

  func test_restoreRoundTrip_waitingForPenaltiesStart() async throws {
    let store = InMemoryActiveMatchSessionStore()
    let viewModel = self.makeViewModel(store: store)
    viewModel.configureMatch(duration: 90, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: true)
    viewModel.createMatch()
    viewModel.startMatch()
    viewModel.endCurrentPeriod()
    viewModel.startHalfTimeManually()
    viewModel.endHalfTimeManually()
    viewModel.startSecondHalfManually()
    viewModel.endCurrentPeriod()
    viewModel.startExtraTimeFirstHalfManually()
    viewModel.endCurrentPeriod()
    viewModel.startExtraTimeSecondHalfManually()
    viewModel.matchTime = "120:00"

    viewModel.endCurrentPeriod()

    let restored = self.makeViewModel(store: store)
    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())

    XCTAssertTrue(restored.waitingForPenaltiesStart)
    XCTAssertEqual(restored.matchTime, "120:00")
  }

  func test_restoreRoundTrip_activePenaltiesPreservesOrderAndUndo() async throws {
    let store = InMemoryActiveMatchSessionStore()
    let viewModel = self.makeViewModel(store: store)
    viewModel.configureMatch(duration: 90, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: true)
    viewModel.createMatch()
    viewModel.waitingForPenaltiesStart = true
    XCTAssertTrue(viewModel.startPenalties(withFirstKicker: .away))
    viewModel.recordPenaltyAttempt(team: .away, result: .scored)
    viewModel.recordPenaltyAttempt(team: .home, result: .missed)

    let restored = self.makeViewModel(store: store)
    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())

    XCTAssertTrue(restored.penaltyShootoutActive)
    XCTAssertEqual(restored.penaltyFirstKicker, .away)
    XCTAssertEqual(restored.nextPenaltyTeam, .away)
    XCTAssertTrue(restored.undoLastPenaltyAttempt())
    XCTAssertEqual(restored.homePenaltiesTaken, 0)
    XCTAssertEqual(restored.awayPenaltiesTaken, 1)
    XCTAssertEqual(restored.nextPenaltyTeam, .home)
  }

  func test_restoreRoundTrip_pausedMatchRehydratesTimerAnchors() async throws {
    let store = InMemoryActiveMatchSessionStore()
    let viewModel = self.makeViewModel(store: store)
    viewModel.configureMatch(duration: 2, periods: 2, halfTimeLength: 1, hasExtraTime: false, hasPenalties: false)
    viewModel.createMatch()
    viewModel.startMatch()
    try await Task.sleep(nanoseconds: 1_100_000_000)
    viewModel.pauseMatch()

    let restored = self.makeViewModel(store: store)
    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())
    try await Task.sleep(nanoseconds: 100_000_000)

    XCTAssertTrue(restored.isPaused)
    XCTAssertGreaterThanOrEqual(parseMMSS(restored.matchTime), 1)
    XCTAssertTrue(restored.isInStoppage)
  }

  func test_restoreRoundTrip_pendingPeriodBoundaryDecision_preservesBoundaryState_withoutReplayingAlert() async throws {
    let store = InMemoryActiveMatchSessionStore()
    let lifecycleHaptics = MatchLifecycleHapticsSpy()
    let viewModel = MatchViewModel(
      history: MockMatchHistoryService(),
      penaltyManager: PenaltyManager(),
      haptics: NoopHaptics(),
      lifecycleHaptics: lifecycleHaptics,
      connectivity: nil,
      backgroundRuntimeManager: nil,
      activeMatchSessionStore: store)

    viewModel.currentMatch = Match(duration: 2, numberOfPeriods: 2, halfTimeLength: 1)
    viewModel.startMatch()

    let reachedBoundary = await self.waitUntil(timeoutSeconds: 3) {
      viewModel.pendingPeriodBoundaryDecision == .firstHalf
    }
    XCTAssertTrue(reachedBoundary)

    let restoredLifecycleHaptics = MatchLifecycleHapticsSpy()
    let restored = MatchViewModel(
      history: MockMatchHistoryService(),
      penaltyManager: PenaltyManager(),
      haptics: NoopHaptics(),
      lifecycleHaptics: restoredLifecycleHaptics,
      connectivity: nil,
      backgroundRuntimeManager: nil,
      activeMatchSessionStore: store)

    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())
    XCTAssertEqual(restored.pendingPeriodBoundaryDecision, .firstHalf)
    XCTAssertFalse(restored.isMatchInProgress)
    XCTAssertFalse(restored.isPaused)
    XCTAssertFalse(restored.waitingForHalfTimeStart)
    XCTAssertTrue(restored.isInStoppage)
    XCTAssertTrue(restoredLifecycleHaptics.playedCues.isEmpty)
  }

  func testRestoredExpiredPeriodRejectsClockActionsUntilPeriodEndIsCommitted() throws {
    let store = InMemoryActiveMatchSessionStore()
    let original = self.makeViewModel(store: store)
    original.currentMatch = Match(duration: 90 * 60, numberOfPeriods: 2, halfTimeLength: 60)
    original.startMatch()
    var boundary = try XCTUnwrap(store.load())
    boundary.pendingPeriodBoundaryDecision = .firstHalf
    boundary.isMatchInProgress = false
    boundary.isInStoppage = true
    let events = boundary.matchEvents.map(\.id)
    let kickoff = boundary.match.startTime

    let restored = self.makeViewModel(store: store)
    restored.restore(from: boundary)
    defer {
      original.resetMatch()
      restored.resetMatch()
    }
    XCTAssertFalse(restored.canStartMatch)
    restored.startMatch()
    restored.pauseMatch()
    XCTAssertFalse(restored.isPaused)
    restored.resumeMatch()
    restored.startNextPeriod()
    XCTAssertFalse(restored.isMatchInProgress)
    XCTAssertTrue(restored.isInStoppage)
    XCTAssertEqual(restored.currentPeriod, 1)
    XCTAssertEqual(restored.pendingPeriodBoundaryDecision, .firstHalf)
    XCTAssertEqual(restored.currentMatch?.startTime, kickoff)
    XCTAssertEqual(restored.matchEvents.map(\.id), events)

    restored.endCurrentPeriod()
    XCTAssertNil(restored.pendingPeriodBoundaryDecision)
    XCTAssertTrue(restored.waitingForHalfTimeStart)
    XCTAssertFalse(restored.canStartMatch)
    restored.startMatch()
    restored.startNextPeriod()
    XCTAssertTrue(restored.waitingForHalfTimeStart)
    XCTAssertFalse(restored.isMatchInProgress)
    XCTAssertEqual(restored.matchEvents.map(\.eventType), boundary.matchEvents.map(\.eventType) + [.periodEnd(1)])
    restored.startHalfTimeManually()
    XCTAssertTrue(restored.isHalfTime)
    XCTAssertFalse(restored.canStartMatch)
    restored.endHalfTimeManually()
    XCTAssertTrue(restored.waitingForSecondHalfStart)
    XCTAssertFalse(restored.canStartMatch)
    restored.startSecondHalfManually()
    XCTAssertEqual(restored.currentPeriod, 2)
    XCTAssertTrue(restored.isMatchInProgress)
  }

  func testExpiredRegulationAndExtraTimeKeepTheirExistingTransitions() throws {
    let store = InMemoryActiveMatchSessionStore()
    let vm = self.makeViewModel(store: store)
    vm.currentMatch = Match(
      duration: 90 * 60,
      numberOfPeriods: 2,
      halfTimeLength: 60,
      hasExtraTime: true,
      hasPenalties: true)
    vm.startMatch()
    var boundary = try XCTUnwrap(store.load())
    defer { vm.resetMatch() }

    boundary.currentPeriod = 2
    boundary.isMatchInProgress = false
    boundary.pendingPeriodBoundaryDecision = .secondHalf
    vm.restore(from: boundary)
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.waitingForET1Start)
    XCTAssertFalse(vm.canStartMatch)

    boundary.currentPeriod = 3
    boundary.pendingPeriodBoundaryDecision = .extraTimeFirstHalf
    vm.restore(from: boundary)
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.waitingForET2Start)
    XCTAssertFalse(vm.canStartMatch)

    boundary.currentPeriod = 4
    boundary.pendingPeriodBoundaryDecision = .extraTimeSecondHalf
    vm.restore(from: boundary)
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.waitingForPenaltiesStart)
    XCTAssertFalse(vm.canStartMatch)

    boundary.currentPeriod = 2
    boundary.pendingPeriodBoundaryDecision = .secondHalf
    boundary.match.hasExtraTime = false
    boundary.match.hasPenalties = false
    vm.restore(from: boundary)
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.isFullTime)
    XCTAssertFalse(vm.canStartMatch)
  }

  func testManualRegulationEndWithPenaltiesAndNoExtraTimeWaitsForFirstKicker() throws {
    let store = InMemoryActiveMatchSessionStore()
    let vm = self.makeViewModel(store: store)
    defer { vm.resetMatch() }
    vm.currentMatch = Match(duration: 90 * 60, numberOfPeriods: 2, halfTimeLength: 60, hasPenalties: true)
    startSecondHalf(in: vm)
    vm.recordGoal(team: .home, goalType: .regular)
    vm.pauseMatch()
    XCTAssertFalse(vm.currentPeriodEndsMatch)

    vm.endCurrentPeriod()
    assertWaitingForPenalties(vm)
    XCTAssertEqual(vm.matchEvents.filter { $0.eventType == .periodEnd(2) }.count, 1)
    XCTAssertEqual(vm.currentMatch?.homeScore, 1)

    // Leaving the picker without selecting a side keeps the match pending.
    let restored = self.makeViewModel(store: store)
    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())
    assertWaitingForPenalties(restored)
    XCTAssertTrue(restored.startPenalties(withFirstKicker: .away))
    XCTAssertTrue(restored.penaltyShootoutActive)
    XCTAssertFalse(restored.waitingForPenaltiesStart)
    XCTAssertEqual(restored.currentPeriod, 3)
    restored.resetMatch()
  }

  func testExpiredRegulationWithPenaltiesAndNoExtraTimeDoesNotFinishMatch() throws {
    let store = InMemoryActiveMatchSessionStore()
    let vm = self.makeViewModel(store: store)
    defer { vm.resetMatch() }
    vm.currentMatch = Match(duration: 90 * 60, numberOfPeriods: 2, halfTimeLength: 60, hasPenalties: true)
    startSecondHalf(in: vm)
    var snapshot = try XCTUnwrap(store.load())
    snapshot.isMatchInProgress = false
    snapshot.pendingPeriodBoundaryDecision = .secondHalf
    vm.restore(from: snapshot)
    XCTAssertFalse(vm.currentPeriodEndsMatch)

    vm.endCurrentPeriod()
    assertWaitingForPenalties(vm)
    XCTAssertEqual(vm.matchEvents.filter { $0.eventType == .periodEnd(2) }.count, 1)
  }

  func testEndingActiveExtraTimeSecondHalfStopsClockAndWaitsForPenalties() {
    let vm = self.makeViewModel(store: InMemoryActiveMatchSessionStore())
    defer { vm.resetMatch() }
    vm.currentMatch = Match(
      duration: 90 * 60,
      numberOfPeriods: 2,
      halfTimeLength: 60,
      hasExtraTime: true,
      hasPenalties: true)
    startSecondHalf(in: vm)
    XCTAssertFalse(vm.currentPeriodEndsMatch)
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.waitingForET1Start)
    XCTAssertFalse(vm.waitingForPenaltiesStart)
    vm.startExtraTimeFirstHalfManually()
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.waitingForET2Start)
    vm.startExtraTimeSecondHalfManually()
    XCTAssertTrue(vm.isMatchInProgress)
    XCTAssertFalse(vm.currentPeriodEndsMatch)

    vm.endCurrentPeriod()
    assertWaitingForPenalties(vm)
    XCTAssertEqual(vm.matchEvents.filter { $0.eventType == .periodEnd(4) }.count, 1)
    XCTAssertTrue(vm.startPenalties(withFirstKicker: .home))
    XCTAssertEqual(vm.currentPeriod, 5)
  }

  private func startSecondHalf(in vm: MatchViewModel) {
    vm.startMatch()
    vm.endCurrentPeriod()
    vm.startHalfTimeManually()
    vm.endHalfTimeManually()
    vm.startSecondHalfManually()
  }

  private func assertWaitingForPenalties(_ vm: MatchViewModel, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(vm.waitingForPenaltiesStart, file: file, line: line)
    XCTAssertFalse(vm.isMatchInProgress, file: file, line: line)
    XCTAssertFalse(vm.isPaused, file: file, line: line)
    XCTAssertFalse(vm.penaltyShootoutActive, file: file, line: line)
    XCTAssertFalse(vm.matchCompleted, file: file, line: line)
    XCTAssertFalse(vm.isFullTime, file: file, line: line)
    XCTAssertNil(vm.pendingPeriodBoundaryDecision, file: file, line: line)
  }

  func test_restoreRoundTrip_preservesFrozenMatchSheets() async throws {
    let store = InMemoryActiveMatchSessionStore()
    let viewModel = self.makeViewModel(store: store)
    viewModel.currentMatch = Match(
      homeTeam: "Home",
      awayTeam: "Away",
      homeMatchSheet: ScheduledMatchSheet(
        sourceTeamName: "Home",
        status: .ready,
        starters: [MatchSheetPlayerEntry(displayName: "Starter", shirtNumber: 9, sortOrder: 1)],
        updatedAt: Date(timeIntervalSince1970: 1_742_000_400)),
      awayMatchSheet: ScheduledMatchSheet(
        sourceTeamName: "Away",
        status: .draft,
        updatedAt: Date(timeIntervalSince1970: 1_742_000_401)))
    viewModel.startMatch()

    let restored = self.makeViewModel(store: store)
    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())
    XCTAssertEqual(restored.currentMatch?.homeMatchSheet?.starters.first?.displayName, "Starter")
    XCTAssertEqual(restored.currentMatch?.awayMatchSheet?.sourceTeamName, "Away")
    XCTAssertTrue(restored.currentMatch?.hasAnyMatchSheetData == true)
    XCTAssertTrue(restored.currentMatch?.areMatchSheetsReadyForWatch == true)
    XCTAssertFalse(restored.currentMatch?.awayMatchSheet?.hasAnyEntries ?? true)
  }

  func testShootout_whenKicksAreCorrected_persistsOnlyCoherentTurnsAndRestoresTheWinner() throws {
    let store = InMemoryActiveMatchSessionStore()
    let model = makeViewModel(store: store)
    model.configureMatch(duration: 90, periods: 2, halfTimeLength: 15, hasExtraTime: false, hasPenalties: true)
    model.createMatch()
    XCTAssertFalse(model.startPenalties(withFirstKicker: .away))
    model.recordGoal(team: .home, goalType: .regular)
    model.recordGoal(team: .away, goalType: .regular)
    XCTAssertNotNil(model.pendingConfirmation)
    model.waitingForPenaltiesStart = true
    let beforeStart = store.writes.count
    XCTAssertTrue(model.startPenalties(withFirstKicker: .away))
    XCTAssertEqual(store.writes.count, beforeStart + 1)
    XCTAssertNil(model.pendingConfirmation)
    XCTAssertFalse(model.startPenalties(withFirstKicker: .home))
    XCTAssertFalse(model.finishDecidedShootout(forTurn: model.penaltyTurnID))
    let firstTurn = model.penaltyTurnID
    XCTAssertFalse(model.recordPenaltyAttempt(team: .home, result: .missed, forTurn: firstTurn))
    XCTAssertTrue(model.recordPenaltyAttempt(team: .away, result: .scored, forTurn: firstTurn))
    XCTAssertFalse(model.recordPenaltyAttempt(team: .away, result: .scored, forTurn: firstTurn))
    XCTAssertTrue(model.undoLastPenaltyAttempt())
    XCTAssertFalse(model.recordPenaltyAttempt(team: .away, result: .scored, forTurn: firstTurn))
    XCTAssertEqual(store.writes.count, beforeStart + 3)

    for _ in 0..<3 {
      XCTAssertTrue(model.recordPenaltyAttempt(team: .away, result: .scored, forTurn: model.penaltyTurnID))
      XCTAssertTrue(model.recordPenaltyAttempt(team: .home, result: .missed, forTurn: model.penaltyTurnID))
    }
    XCTAssertTrue(model.isPenaltyShootoutDecided)
    XCTAssertEqual(model.penaltyWinner, .away)
    XCTAssertFalse(model.recordPenaltyAttempt(team: .away, result: .scored))
    let decidedTurn = model.penaltyTurnID
    XCTAssertEqual(store.writes.count, beforeStart + 9)

    let restored = makeViewModel(store: store)
    XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())
    XCTAssertTrue(restored.penaltyShootoutActive)
    XCTAssertEqual(restored.penaltyWinner, .away)
    XCTAssertFalse(restored.finishDecidedShootout(forTurn: decidedTurn))
    XCTAssertTrue(restored.undoLastPenaltyAttempt())
    XCTAssertFalse(restored.isPenaltyShootoutDecided)
    XCTAssertNil(restored.penaltyWinner)
    XCTAssertEqual(restored.nextPenaltyTeam, .home)
    XCTAssertTrue(restored.recordPenaltyAttempt(team: .home, result: .missed, forTurn: restored.penaltyTurnID))
    let endTurn = restored.penaltyTurnID
    let beforeEnd = store.writes.count
    XCTAssertTrue(restored.finishDecidedShootout(forTurn: endTurn))
    XCTAssertEqual(store.writes.count, beforeEnd + 1)
    XCTAssertFalse(restored.finishDecidedShootout(forTurn: endTurn))
    XCTAssertFalse(restored.undoLastPenaltyAttempt())

    let fullTime = makeViewModel(store: store)
    XCTAssertTrue(fullTime.restorePersistedActiveMatchSessionIfAvailable())
    XCTAssertTrue(fullTime.isFullTime)
    XCTAssertFalse(fullTime.penaltyShootoutActive)
    XCTAssertFalse(fullTime.startPenalties(withFirstKicker: .home))
    for snapshot in store.writes.dropFirst(beforeStart) {
      let state = snapshot.penaltyState
      XCTAssertTrue(state.hasChosenFirstKicker)
      XCTAssertEqual(state.firstKicker, .away)
      XCTAssertEqual(state.homeTaken, state.homeResults.count)
      XCTAssertEqual(state.awayTaken, state.awayResults.count)
      XCTAssertEqual(state.attemptStack.count, state.homeTaken + state.awayTaken)
      var attempts = 0
      var starts = 0
      var ends = 0
      for event in snapshot.matchEvents {
        switch event.eventType {
        case .penaltyAttempt: attempts += 1
        case .penaltiesStart: starts += 1
        case .penaltiesEnd: ends += 1
        default: break
        }
      }
      XCTAssertEqual(attempts, state.attemptStack.count)
      XCTAssertEqual(starts, snapshot.penaltyStartEventLogged || snapshot.isFullTime ? 1 : 0)
      XCTAssertEqual(ends, snapshot.isFullTime ? 1 : 0)
      XCTAssertEqual(state.isActive, !snapshot.isFullTime)
    }
  }

  func testMatchToResume_excludesDraftAndReset_butIncludesBreaksShootoutAndFullTime() {
    let model = makeViewModel(store: InMemoryActiveMatchSessionStore())
    model.configureMatch(duration: 90, periods: 2, halfTimeLength: 15, hasExtraTime: false, hasPenalties: true)
    model.createMatch()
    XCTAssertFalse(model.hasMatchToResume)
    model.startMatch()
    XCTAssertTrue(model.hasMatchToResume)
    model.pauseMatch()
    XCTAssertTrue(model.hasMatchToResume)
    model.resumeMatch()
    model.endCurrentPeriod()
    XCTAssertTrue(model.hasMatchToResume)
    model.startHalfTimeManually()
    XCTAssertTrue(model.hasMatchToResume)
    model.endHalfTimeManually()
    XCTAssertTrue(model.hasMatchToResume)
    model.startSecondHalfManually()
    model.endCurrentPeriod()
    XCTAssertTrue(model.hasMatchToResume)
    XCTAssertTrue(model.startPenalties(withFirstKicker: .home))
    XCTAssertTrue(model.hasMatchToResume)
    for _ in 0..<3 {
      model.recordPenaltyAttempt(team: .home, result: .scored)
      model.recordPenaltyAttempt(team: .away, result: .missed)
    }
    XCTAssertTrue(model.finishDecidedShootout(forTurn: model.penaltyTurnID))
    XCTAssertTrue(model.hasMatchToResume)
    model.resetMatch()
    XCTAssertFalse(model.hasMatchToResume)
  }

  func testReset_duringShootout_discardsSessionWithoutPublishingAnIntermediateKickoff() throws {
    let store = InMemoryActiveMatchSessionStore()
    let model = makeViewModel(store: store)
    model.configureMatch(duration: 90, periods: 1, halfTimeLength: 15, hasExtraTime: false, hasPenalties: true)
    model.createMatch()
    model.startMatch()
    model.recordGoal(team: .home, goalType: .regular)
    model.recordGoal(team: .away, goalType: .regular)
    model.endCurrentPeriod()
    XCTAssertTrue(model.startPenalties(withFirstKicker: .away))
    XCTAssertTrue(model.recordPenaltyAttempt(team: .away, result: .scored, forTurn: model.penaltyTurnID))
    let writesBeforeReset = store.writes.count
    XCTAssertEqual(try store.load()?.penaltyState.awayScored, 1)

    model.resetMatch()

    XCTAssertEqual(store.writes.count, writesBeforeReset)
    XCTAssertNil(try store.load())
    XCTAssertFalse(model.hasMatchToResume)
    XCTAssertTrue(model.canStartMatch)
    XCTAssertTrue(model.matchEvents.isEmpty)
    XCTAssertEqual(model.currentMatch?.homeScore, 0)
    XCTAssertEqual(model.currentMatch?.awayScore, 0)
    XCTAssertFalse(model.penaltyShootoutActive)
    XCTAssertFalse(model.hasChosenPenaltyFirstKicker)
    XCTAssertEqual(model.awayPenaltiesTaken, 0)
    XCTAssertEqual(model.awayPenaltiesScored, 0)
    model.startMatch()
    let restarted = try XCTUnwrap(store.load())
    XCTAssertFalse(restarted.penaltyState.isActive)
    XCTAssertTrue(restarted.penaltyState.attemptStack.isEmpty)
    XCTAssertTrue(restarted.penaltyState.awayResults.isEmpty)
    model.resetMatch()
  }

  func testCompoundActions_whenSaved_writeTheEventAndStatisticTogether() throws {
    let store = InMemoryActiveMatchSessionStore()
    let model = makeViewModel(store: store)
    model.createMatch()
    model.startMatch()
    let before = store.writes.count
    model.recordGoal(team: .home, goalType: .regular)
    model.recordCard(team: .away, cardType: .yellow, recipientType: .player, reason: "Foul")
    model.recordSubstitution(team: .home, playerOut: 8, playerIn: 16)
    let changes = Array(store.writes.dropFirst(before))
    XCTAssertEqual(changes.count, 3)
    XCTAssertEqual(changes.map(\.match.homeScore), [1, 1, 1])
    XCTAssertEqual(changes.map(\.match.awayYellowCards), [0, 1, 1])
    XCTAssertEqual(changes.map(\.match.homeSubs), [0, 0, 1])
    let afterFirst = try XCTUnwrap(changes.first?.matchEvents.count)
    XCTAssertEqual(changes.last?.matchEvents.count, afterFirst + 2)
    for _ in 0..<3 { XCTAssertTrue(model.undoLastUserEvent()) }
    let undos = Array(store.writes.dropFirst(before + 3))
    XCTAssertEqual(undos.count, 3)
    XCTAssertEqual(undos.map(\.match.homeScore), [1, 1, 0])
    XCTAssertEqual(undos.map(\.match.awayYellowCards), [1, 0, 0])
    XCTAssertEqual(undos.map(\.match.homeSubs), [0, 0, 0])
    XCTAssertEqual(undos.map(\.matchEvents.count), [afterFirst + 1, afterFirst, afterFirst - 1])
  }

  private func makeViewModel(store: InMemoryActiveMatchSessionStore) -> MatchViewModel {
    MatchViewModel(
      history: MockMatchHistoryService(),
      penaltyManager: PenaltyManager(),
      haptics: NoopHaptics(),
      connectivity: nil,
      backgroundRuntimeManager: nil,
      activeMatchSessionStore: store)
  }

  func waitUntil(timeoutSeconds: TimeInterval, condition: @escaping () -> Bool) async -> Bool {
    let timeoutNanos = UInt64(timeoutSeconds * 1_000_000_000)
    let stepNanos: UInt64 = 100_000_000
    var elapsedNanos: UInt64 = 0

    while elapsedNanos < timeoutNanos {
      if condition() { return true }
      try? await Task.sleep(nanoseconds: stepNanos)
      elapsedNanos += stepNanos
    }

    return condition()
  }
}

@MainActor
private final class InMemoryActiveMatchSessionStore: ActiveMatchSessionStoring {
  private(set) var writes = [ActiveMatchSessionSnapshot]()
  private var snapshot: ActiveMatchSessionSnapshot?

  func load() throws -> ActiveMatchSessionSnapshot? {
    self.snapshot
  }

  func save(_ snapshot: ActiveMatchSessionSnapshot) throws {
    writes.append(snapshot)
    self.snapshot = snapshot
  }

  func clear() throws {
    self.snapshot = nil
  }
}

@MainActor
private final class MockMatchHistoryService: MatchHistoryStoring {
  func loadAll() throws -> [CompletedMatch] { [] }
  func save(_ match: CompletedMatch) throws {}
  func delete(id: UUID) throws {}
  func wipeAll() throws {}
}

private final class MatchLifecycleHapticsSpy: MatchLifecycleHapticsProviding {
  private(set) var playedCues: [MatchLifecycleHapticCue] = []

  func play(_ cue: MatchLifecycleHapticCue) {
    self.playedCues.append(cue)
  }

  func cancelPendingPlayback() {}
}
