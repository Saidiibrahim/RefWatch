import XCTest
@testable import RefWatchCore

@MainActor
final class ExtraTimeAndPenaltiesTests: XCTestCase {
  func test_transition_to_ET_when_hasExtraTime() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: false)

    vm.startMatch()
    vm.startNextPeriod() // move to second half
    vm.endCurrentPeriod() // end regulation

    XCTAssertTrue(vm.waitingForET1Start)
  }

  func test_ET_period_start_events_and_transitions() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: false)

    vm.startMatch()
    vm.startNextPeriod()
    vm.endCurrentPeriod() // end regulation -> ET1 waiting
    XCTAssertTrue(vm.waitingForET1Start)

    vm.startExtraTimeFirstHalfManually()
    XCTAssertEqual(vm.currentPeriod, 3)
    if let last = vm.matchEvents.last {
      switch last.eventType {
      case let .periodStart(p): XCTAssertEqual(p, 3)
      default: XCTFail("Expected periodStart(3) event")
      }
    } else {
      XCTFail("Expected at least one event after starting ET1")
    }

    vm.endCurrentPeriod() // end ET1 -> ET2 waiting
    XCTAssertTrue(vm.waitingForET2Start)

    vm.startExtraTimeSecondHalfManually()
    XCTAssertEqual(vm.currentPeriod, 4)
    if let last = vm.matchEvents.last {
      switch last.eventType {
      case let .periodStart(p): XCTAssertEqual(p, 4)
      default: XCTFail("Expected periodStart(4) event")
      }
    }
  }

  func test_transition_to_penalties_after_et_when_hasPenalties() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: true)
    vm.startMatch()
    vm.startNextPeriod()
    vm.endCurrentPeriod() // -> ET1 waiting
    vm.startExtraTimeFirstHalfManually()
    vm.endCurrentPeriod() // -> ET2 waiting
    vm.startExtraTimeSecondHalfManually()

    vm.endCurrentPeriod() // end ET2 -> penalties waiting
    XCTAssertTrue(vm.waitingForPenaltiesStart)
  }

  func test_endCurrentPeriod_routes_to_ET1_when_hasExtraTime() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: false)
    vm.currentPeriod = 2
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.waitingForET1Start)
  }

  func test_endCurrentPeriod_routes_to_penalties_when_hasPenalties_after_ET2() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: true)
    vm.currentPeriod = 4
    vm.endCurrentPeriod()
    XCTAssertTrue(vm.waitingForPenaltiesStart)
  }

  func test_total_match_time_in_ET2_includes_regulation_and_ET1() async throws {
    let timer = TimerManager()
    let match = Match(
      duration: 20,
      numberOfPeriods: 2,
      halfTimeLength: 5,
      extraTimeHalfLength: 5,
      hasExtraTime: true,
      hasPenalties: false)

    // The paused restore emits one snapshot without scheduling a timer tick.
    let updated = expectation(description: "Restored ET2 snapshot")
    var restored: TimerManager.Snapshot?
    timer.restorePeriod(
      match: match,
      currentPeriod: 4,
      persistenceState: .init(periodStartTime: Date().addingTimeInterval(-2.5)),
      isPaused: true,
      onTick: {
        restored = $0
        updated.fulfill()
      },
      onPeriodEnd: { XCTFail("A paused period should not end") })
    await fulfillment(of: [updated], timeout: 1)

    let snapshot = try XCTUnwrap(restored)
    let periodElapsed = parseMMSS(snapshot.periodTime)
    XCTAssertGreaterThanOrEqual(periodElapsed, 2)
    XCTAssertEqual(parseMMSS(snapshot.matchTime), 25 + periodElapsed)
  }

  func test_penalty_attempt_logging_and_tallies() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: true)

    vm.waitingForPenaltiesStart = true
    vm.beginPenaltiesIfNeeded()
    XCTAssertTrue(vm.penaltyShootoutActive)
    XCTAssertEqual(vm.currentPeriod, 5)

    let priorCount = vm.matchEvents.count

    vm.recordPenaltyAttempt(team: .home, result: .scored)
    vm.recordPenaltyAttempt(team: .away, result: .missed)

    XCTAssertEqual(vm.homePenaltiesTaken, 1)
    XCTAssertEqual(vm.homePenaltiesScored, 1)
    XCTAssertEqual(vm.awayPenaltiesTaken, 1)
    XCTAssertEqual(vm.awayPenaltiesScored, 0)
    XCTAssertEqual(vm.homePenaltyResults.count, 1)
    XCTAssertEqual(vm.homePenaltyResults.first, .scored)
    XCTAssertEqual(vm.awayPenaltyResults.count, 1)
    XCTAssertEqual(vm.awayPenaltyResults.first, .missed)

    // The first attempt lazily records penaltiesStart, then both attempts are logged.
    XCTAssertEqual(vm.matchEvents.count, priorCount + 3)

    vm.endPenaltiesAndProceed()
    XCTAssertFalse(vm.penaltyShootoutActive)
    XCTAssertTrue(vm.isFullTime)
  }

  func test_undoLastPenaltyAttempt_revertsTallies_and_removes_event() async throws {
    let vm = MatchViewModel()
    vm.beginPenaltiesIfNeeded()

    vm.recordPenaltyAttempt(team: .home, result: .scored)
    vm.recordPenaltyAttempt(team: .away, result: .missed)

    let eventsBeforeUndo = vm.matchEvents.count

    XCTAssertTrue(vm.undoLastPenaltyAttempt())
    XCTAssertEqual(vm.homePenaltiesTaken, 1)
    XCTAssertEqual(vm.homePenaltyResults.count, 1)
    XCTAssertEqual(vm.awayPenaltiesTaken, 0)
    XCTAssertTrue(vm.awayPenaltyResults.isEmpty)
    XCTAssertEqual(vm.matchEvents.count, eventsBeforeUndo - 1)
  }

  func test_swapPenaltyOrder_toggles_first_kicker() async throws {
    let vm = MatchViewModel()
    vm.beginPenaltiesIfNeeded()

    XCTAssertEqual(vm.penaltyFirstKicker, .home)
    XCTAssertFalse(vm.hasChosenPenaltyFirstKicker)

    vm.swapPenaltyOrder()

    XCTAssertEqual(vm.penaltyFirstKicker, .away)
    XCTAssertTrue(vm.hasChosenPenaltyFirstKicker)
  }

  func test_penalties_next_team_and_early_win_detection() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: true)
    vm.beginPenaltiesIfNeeded()

    XCTAssertEqual(vm.nextPenaltyTeam, .home)

    vm.recordPenaltyAttempt(team: .home, result: .scored)
    XCTAssertEqual(vm.nextPenaltyTeam, .away)
    vm.recordPenaltyAttempt(team: .away, result: .missed)
    XCTAssertEqual(vm.nextPenaltyTeam, .home)
    vm.recordPenaltyAttempt(team: .home, result: .scored)
    vm.recordPenaltyAttempt(team: .away, result: .missed)
    vm.recordPenaltyAttempt(team: .home, result: .scored)
    vm.recordPenaltyAttempt(team: .away, result: .missed)
    // At 3-0 after three attempts each, Away's two remaining kicks cannot tie.
    XCTAssertTrue(vm.isPenaltyShootoutDecided)
    XCTAssertEqual(vm.penaltyWinner, .home)
  }

  func test_sudden_death_decision_after_equal_attempts() async throws {
    let vm = MatchViewModel()
    vm.configureMatch(duration: 45, periods: 2, halfTimeLength: 15, hasExtraTime: true, hasPenalties: true)
    vm.beginPenaltiesIfNeeded()

    for i in 0..<5 {
      if i < 4 {
        vm.recordPenaltyAttempt(team: .home, result: .scored)
      } else {
        vm.recordPenaltyAttempt(team: .home, result: .missed)
      }
      if i < 4 {
        vm.recordPenaltyAttempt(team: .away, result: .scored)
      } else {
        vm.recordPenaltyAttempt(team: .away, result: .missed)
      }
    }
    XCTAssertFalse(vm.isPenaltyShootoutDecided)

    vm.recordPenaltyAttempt(team: .home, result: .scored)
    XCTAssertFalse(vm.isPenaltyShootoutDecided)
    vm.recordPenaltyAttempt(team: .away, result: .missed)
    XCTAssertTrue(vm.isPenaltyShootoutDecided)
    XCTAssertEqual(vm.penaltyWinner, .home)
  }

  func test_penalty_event_contains_round_number_and_first_kicker_setting() async throws {
    let vm = MatchViewModel()
    vm.beginPenaltiesIfNeeded()

    vm.setPenaltyFirstKicker(.away)
    XCTAssertEqual(vm.nextPenaltyTeam, .away)

    vm.recordPenaltyAttempt(team: .away, result: .scored)
    if let last = vm.matchEvents.last {
      switch last.eventType {
      case let .penaltyAttempt(details):
        XCTAssertEqual(details.round, 1)
      default:
        XCTFail("Expected penaltyAttempt event with round number")
      }
    } else {
      XCTFail("Expected an event after penalty attempt")
    }
  }

  func test_penaltyUndo_afterMidShootoutSwap_removesActualLastTeam() async throws {
    let manager = PenaltyManager()
    manager.begin()
    manager.setFirstKicker(.home)

    manager.recordAttempt(team: .home, result: .scored)
    manager.recordAttempt(team: .away, result: .missed)

    manager.swapKickingOrder() // swap after attempts exist

    manager.recordAttempt(team: .away, result: .scored)

    XCTAssertEqual(manager.homeTaken, 1)
    XCTAssertEqual(manager.awayTaken, 2)

    let undoResult = manager.undoLastAttempt()

    XCTAssertNotNil(undoResult)
    XCTAssertEqual(undoResult?.team, .away)
    XCTAssertEqual(manager.homeTaken, 1)
    XCTAssertEqual(manager.awayTaken, 1)
    XCTAssertEqual(manager.homeResults.count, 1)
    XCTAssertEqual(manager.awayResults.count, 1)
  }

  func test_isSuddenDeathActive_after_five_each() async throws {
    let vm = MatchViewModel()
    vm.beginPenaltiesIfNeeded()

    for _ in 0..<5 {
      vm.recordPenaltyAttempt(team: .home, result: .scored)
      vm.recordPenaltyAttempt(team: .away, result: .scored)
    }
    XCTAssertTrue(vm.isSuddenDeathActive)
  }

  func test_swapOrder_multiple_times_with_undo_maintains_correct_stack() async throws {
    let manager = PenaltyManager()
    manager.begin()
    manager.setFirstKicker(.home)

    // Record initial attempts
    manager.recordAttempt(team: .home, result: .scored)
    manager.recordAttempt(team: .away, result: .missed)

    XCTAssertEqual(manager.homeTaken, 1)
    XCTAssertEqual(manager.awayTaken, 1)

    // Swap multiple times
    manager.swapKickingOrder()
    manager.swapKickingOrder()
    manager.swapKickingOrder()

    // An odd number of swaps puts Away first for the next pair.
    XCTAssertEqual(manager.nextTeam, .away)
    manager.recordAttempt(team: .home, result: .missed)
    XCTAssertEqual(manager.homeTaken, 1, "Ignore a stale tap for the previous order")
    manager.recordAttempt(team: .away, result: .scored)
    manager.recordAttempt(team: .home, result: .scored)
    XCTAssertEqual(manager.homeTaken, 2)
    XCTAssertEqual(manager.awayTaken, 2)

    XCTAssertEqual(manager.undoLastAttempt()?.team, .home)
    XCTAssertEqual(manager.homeTaken, 1)
    XCTAssertEqual(manager.awayTaken, 2)
    XCTAssertEqual(manager.undoLastAttempt()?.team, .away)
    XCTAssertEqual(manager.homeTaken, 1)
    XCTAssertEqual(manager.awayTaken, 1)
    XCTAssertEqual(manager.nextTeam, .away)
  }

  func test_undo_with_equal_attempts_after_swap_uses_stack_not_firstKicker() async throws {
    let manager = PenaltyManager()
    manager.begin()
    manager.setFirstKicker(.home)

    // Equal attempts scenario: home -> away
    manager.recordAttempt(team: .home, result: .scored)
    manager.recordAttempt(team: .away, result: .missed)

    // Now both teams have 1 attempt each
    XCTAssertEqual(manager.homeTaken, 1)
    XCTAssertEqual(manager.awayTaken, 1)

    // Swap order (firstKicker changes from .home to .away)
    manager.swapKickingOrder()

    // The undo should still correctly identify the last team (away) via the stack
    let undoResult = manager.undoLastAttempt()
    XCTAssertNotNil(undoResult)
    XCTAssertEqual(undoResult?.team, .away) // Should be away, not home
    XCTAssertEqual(manager.homeTaken, 1)
    XCTAssertEqual(manager.awayTaken, 0)
  }
}
