//
//  RefWatch_Watch_AppUITests.swift
//  RefWatch Watch AppUITests
//
//  Created by Ibrahim Saidi on 11/1/2025.
//

import XCTest

extension XCUIApplication {
  func launchRefWatch() {
    self.launchArguments.append("--refwatch-ui-testing")
    self.launchEnvironment["REFWATCH_UI_TEST_PROCESS"] = "1"
    self.launch()
  }
}

final class RefWatch_Watch_AppUITests: XCTestCase {
  override func setUpWithError() throws {
    // Put setup code here. This method is called before the invocation of each test method in the class.

    // In UI tests it is usually best to stop immediately when a failure occurs.
    continueAfterFailure = false

    // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests
    // before they run. The setUp method is a good place to do this.
  }

  override func tearDownWithError() throws {
    // Put teardown code here. This method is called after the invocation of each test method in the class.
  }

  @MainActor
  func testLaunchWithoutAnActiveMatchShowsStart() {
    let app = XCUIApplication()
    app.launchRefWatch()
    self.assertIdle(in: app)
  }

  @MainActor
  func testLaunchPerformance() throws {
    if #available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 7.0, *) {
      // This measures how long it takes to launch your application.
      measure(metrics: [XCTApplicationLaunchMetric()]) {
        XCUIApplication().launchRefWatch()
      }
    }
  }
}

// MARK: - End-to-end lifecycle UI test

extension RefWatch_Watch_AppUITests {
  @MainActor
  private func createMatchAndOpenActions(in app: XCUIApplication) -> XCUIElement {
    self.tapStartFlow(in: app)
    self.tapCreateMatch(in: app)
    self.tapStartMatch(in: app)

    // Kickoff: select home and confirm
    XCTAssertTrue(app.buttons["homeTeamButton"].waitForExistence(timeout: 3))
    app.buttons["homeTeamButton"].tap()
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].isHittable)
    app.buttons["kickoffConfirmButton"].tap()

    // Long-press timer area to open actions
    let timer = app.otherElements.matching(identifier: "timerArea").firstMatch
    XCTAssertTrue(timer.waitForExistence(timeout: 45))
    timer.press(forDuration: 1.0)
    return timer
  }

  @MainActor
  func testDiscardDuringPlayRequiresConfirmationAndReturnsToStart() {
    let app = XCUIApplication()
    app.launchRefWatch()
    _ = self.createMatchAndOpenActions(in: app)
    self.tapFirstAvailable(["Options"], in: app, timeout: 10)
    XCTAssertFalse(app.buttons["Home"].exists)
    let option = app.buttons["discardMatchOption"]
    XCTAssertTrue(self.tapIfExists(option, timeout: 8))
    XCTAssertTrue(self.tapIfExists(app.buttons["Cancel"], timeout: 8))
    XCTAssertTrue(self.tapIfExists(option, timeout: 8))
    XCTAssertTrue(self.tapIfExists(app.buttons["Discard"], timeout: 8))
    self.assertIdle(in: app)
  }

  @MainActor
  func testCreate_Kickoff_Run_EndMatch_Idle() throws {
    let app = XCUIApplication()
    app.launchRefWatch()
    let timer = self.createMatchAndOpenActions(in: app)

    // End first half
    self.tapEndCurrentPeriod(in: app)
    self.confirmYesIfPresent(in: app)

    // Start the half-time clock, then immediately advance to the second half.
    self.startAndAdvanceFromHalfTime(in: app)

    // Second half kickoff auto-selects team; confirm
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].waitForExistence(timeout: 15))
    app.buttons["kickoffConfirmButton"].tap()

    // End second half
    XCTAssertTrue(timer.waitForExistence(timeout: 45))
    timer.press(forDuration: 1.0)
    self.tapEndCurrentPeriod(in: app)
    self.confirmYesIfPresent(in: app)
    self.completeFullTimeMatch(in: app)

    // Validate we're back to idle
    self.assertIdle(in: app)
  }
}

// MARK: - End-to-end lifecycle UI test (ET + Penalties)

extension RefWatch_Watch_AppUITests {
  @MainActor
  func testCreate_Kickoff_ET_Penalties_EndMatch_Idle() throws {
    let app = XCUIApplication()
    app.launchRefWatch()

    // Start Match entry
    self.tapStartFlow(in: app)

    // Create Match
    self.tapCreateMatch(in: app)

    // Enable Extra Time and Penalties
    self.toggleSwitchOrStaticText("Extra Time", in: app)
    self.toggleSwitchOrStaticText("Penalties", in: app)

    // Start the match
    self.tapStartMatch(in: app)

    // Kickoff first half: select home and confirm
    XCTAssertTrue(app.buttons["homeTeamButton"].waitForExistence(timeout: 3))
    app.buttons["homeTeamButton"].tap()
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].isHittable)
    app.buttons["kickoffConfirmButton"].tap()

    // End first half
    let timer = app.otherElements.matching(identifier: "timerArea").firstMatch
    XCTAssertTrue(timer.waitForExistence(timeout: 45))
    timer.press(forDuration: 1.0)
    self.tapEndCurrentPeriod(in: app)
    self.confirmYesIfPresent(in: app)

    // Start the half-time clock, then immediately advance to the second half.
    self.startAndAdvanceFromHalfTime(in: app)

    // Kickoff second half (auto-selected team); confirm
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].isHittable)
    app.buttons["kickoffConfirmButton"].tap()

    // End second half (regulation)
    XCTAssertTrue(timer.waitForExistence(timeout: 45))
    timer.press(forDuration: 1.0)
    self.tapEndCurrentPeriod(in: app)
    self.confirmYesIfPresent(in: app)

    // ET1 kickoff: select home and confirm
    XCTAssertTrue(app.buttons["homeTeamButton"].waitForExistence(timeout: 15))
    app.buttons["homeTeamButton"].tap()
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].isHittable)
    app.buttons["kickoffConfirmButton"].tap()

    // End ET1
    XCTAssertTrue(timer.waitForExistence(timeout: 45))
    timer.press(forDuration: 1.0)
    self.tapEndCurrentPeriod(in: app)
    self.confirmYesIfPresent(in: app)

    // ET2 kickoff: confirm (default selected)
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["kickoffConfirmButton"].isHittable)
    app.buttons["kickoffConfirmButton"].tap()

    // End ET2 -> penalties
    XCTAssertTrue(timer.waitForExistence(timeout: 45))
    timer.press(forDuration: 1.0)
    self.tapEndCurrentPeriod(in: app)
    self.confirmYesIfPresent(in: app)

    // Both first-kicker choices appear after the Actions sheet closes.
    XCTAssertTrue(app.buttons["firstKickerHomeBtn"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["firstKickerAwayBtn"].isHittable)
    let homeTeam = self.tapHomeFirstKicker(in: app)
    let endShootout = app.buttons["endShootoutButton"]
    XCTAssertFalse(endShootout.exists)

    // RefWatch defaults to five kicks per side. Three complete rounds ending
    // 3–0 leave the away side only two possible kicks, so the shootout ends.
    for _ in 0..<2 {
      self.tapPenaltyControl("homeScorePenaltyBtn", in: app)
      self.tapPenaltyControl("awayMissPenaltyBtn", in: app)
    }
    self.tapPenaltyControl("homeScorePenaltyBtn", in: app)
    let decidingKick = app.buttons["awayMissPenaltyBtn"]
    self.waitForPenaltyControl(decidingKick)
    decidingKick.doubleTap()

    let winner = app.descendants(matching: .any)["penaltyWinner"]
    XCTAssertTrue(winner.waitForExistence(timeout: 5))
    XCTAssertEqual(winner.label, "Winner · \(homeTeam)")
    XCTAssertFalse(app.buttons["homeScorePenaltyBtn"].exists)
    XCTAssertFalse(app.buttons["awayMissPenaltyBtn"].exists)
    XCTAssertTrue(app.buttons["endShootoutButton"].isHittable)
    self.attachPenaltyScreen(in: app, named: "Shootout decided")

    self.tapPenaltyControl("penaltyOptionsButton", in: app)
    self.tapPenaltyOption("Undo Last Kick", in: app)
    self.tapPenaltyControl("awayMissPenaltyBtn", in: app)
    XCTAssertTrue(winner.waitForExistence(timeout: 5))
    XCTAssertEqual(winner.label, "Winner · \(homeTeam)")
    self.tapPenaltyControl("endShootoutButton", in: app)

    // End Shootout routes directly to the Full Time completion surface.
    self.completeFullTimeMatch(in: app)

    // Back to idle
    self.assertIdle(in: app)
  }
}

// MARK: - Restore routing UI tests

extension RefWatch_Watch_AppUITests {
  @MainActor
  func testLaunchWithWaitingPenaltiesSnapshotOpensFirstKickerScreen() throws {
    let app = XCUIApplication()
    app.launchEnvironment["REFWATCH_ACTIVE_MATCH_SNAPSHOT_BASE64"] = try encodedSnapshot(
      currentPeriod: 4,
      waitingForPenaltiesStart: true)

    app.launchRefWatch()

    XCTAssertTrue(app.buttons["firstKickerHomeBtn"].waitForExistence(timeout: 20))
  }

  @MainActor
  func testLaunchWithWaitingHalfTimeSnapshotOpensTimerSurface() throws {
    let app = XCUIApplication()
    app.launchEnvironment["REFWATCH_ACTIVE_MATCH_SNAPSHOT_BASE64"] = try encodedSnapshot(
      currentPeriod: 1,
      waitingForHalfTimeStart: true,
      matchTime: "45:00")

    app.launchRefWatch()

    XCTAssertTrue(app.staticTexts["Half Time"].waitForExistence(timeout: 20))
  }

  @MainActor
  func testLaunchWithPendingFinalSaveOffersRetryThenReturnsToIdle() throws {
    let app = XCUIApplication()
    app.launchEnvironment["REFWATCH_ACTIVE_MATCH_SNAPSHOT_BASE64"] = try encodedSnapshot(
      currentPeriod: 2,
      matchTime: "90:00",
      pendingFinalSave: true)
    app.launchRefWatch()

    let retry = app.buttons["fullTimeCompleteMatchButton"]
    XCTAssertTrue(retry.waitForExistence(timeout: 20))
    XCTAssertTrue(retry.label.contains("Retry Save"))
    retry.tap()
    self.assertIdle(in: app)
  }
}

private func encodedSnapshot(
  currentPeriod: Int,
  waitingForHalfTimeStart: Bool = false,
  waitingForPenaltiesStart: Bool = false,
  matchTime: String = "00:00",
  pendingFinalSave: Bool = false,
  penaltyState: EncodedPenaltyShootoutSnapshot = EncodedPenaltyShootoutSnapshot(),
  homeTeam: String = "Home",
  awayTeam: String = "Away"
) throws -> String {
  let match = EncodedMatch(
    homeTeam: homeTeam,
    awayTeam: awayTeam,
    hasExtraTime: true,
    hasPenalties: true,
    penaltyInitialRounds: penaltyState.initialRounds)
  let snapshot = EncodedActiveMatchSessionSnapshot(
    match: match,
    currentPeriod: currentPeriod,
    isMatchInProgress: false,
    isHalfTime: false,
    isPaused: false,
    waitingForMatchStart: false,
    waitingForHalfTimeStart: waitingForHalfTimeStart,
    waitingForSecondHalfStart: false,
    waitingForET1Start: false,
    waitingForET2Start: false,
    waitingForPenaltiesStart: waitingForPenaltiesStart,
    isFullTime: pendingFinalSave,
    matchCompleted: false,
    displayState: EncodedActiveMatchDisplayState(
      matchTime: matchTime,
      periodTime: "00:00",
      periodTimeRemaining: "00:00",
      halfTimeRemaining: "00:00",
      halfTimeElapsed: "00:00",
      formattedStoppageTime: "00:00"),
    isInStoppage: false,
    homeTeamKickingOff: true,
    homeTeamKickingOffET1: nil,
    matchEvents: [],
    penaltyState: penaltyState,
    timerState: EncodedTimerPersistenceState(),
    penaltyStartEventLogged: penaltyState.isActive,
    pendingCompletion: pendingFinalSave ? EncodedPendingCompletion(match: match) : nil)

  return try JSONEncoder().encode(snapshot).base64EncodedString()
}

private struct EncodedActiveMatchSessionSnapshot: Codable {
  let schemaVersion: Int
  let match: EncodedMatch
  let currentPeriod: Int
  let isMatchInProgress: Bool
  let isHalfTime: Bool
  let isPaused: Bool
  let waitingForMatchStart: Bool
  let waitingForHalfTimeStart: Bool
  let waitingForSecondHalfStart: Bool
  let waitingForET1Start: Bool
  let waitingForET2Start: Bool
  let waitingForPenaltiesStart: Bool
  let isFullTime: Bool
  let matchCompleted: Bool
  let displayState: EncodedActiveMatchDisplayState
  let isInStoppage: Bool
  let homeTeamKickingOff: Bool
  let homeTeamKickingOffET1: Bool?
  let matchEvents: [EncodedMatchEventRecord]
  let penaltyState: EncodedPenaltyShootoutSnapshot
  let timerState: EncodedTimerPersistenceState
  let penaltyStartEventLogged: Bool
  let savedAt: Date
  let pendingCompletion: EncodedPendingCompletion?

  init(
    schemaVersion: Int = 1,
    match: EncodedMatch,
    currentPeriod: Int,
    isMatchInProgress: Bool,
    isHalfTime: Bool,
    isPaused: Bool,
    waitingForMatchStart: Bool,
    waitingForHalfTimeStart: Bool,
    waitingForSecondHalfStart: Bool = false,
    waitingForET1Start: Bool = false,
    waitingForET2Start: Bool = false,
    waitingForPenaltiesStart: Bool,
    isFullTime: Bool,
    matchCompleted: Bool,
    displayState: EncodedActiveMatchDisplayState,
    isInStoppage: Bool,
    homeTeamKickingOff: Bool,
    homeTeamKickingOffET1: Bool?,
    matchEvents: [EncodedMatchEventRecord],
    penaltyState: EncodedPenaltyShootoutSnapshot,
    timerState: EncodedTimerPersistenceState,
    penaltyStartEventLogged: Bool,
    savedAt: Date = Date(),
    pendingCompletion: EncodedPendingCompletion? = nil)
  {
    self.schemaVersion = schemaVersion
    self.match = match
    self.currentPeriod = currentPeriod
    self.isMatchInProgress = isMatchInProgress
    self.isHalfTime = isHalfTime
    self.isPaused = isPaused
    self.waitingForMatchStart = waitingForMatchStart
    self.waitingForHalfTimeStart = waitingForHalfTimeStart
    self.waitingForSecondHalfStart = waitingForSecondHalfStart
    self.waitingForET1Start = waitingForET1Start
    self.waitingForET2Start = waitingForET2Start
    self.waitingForPenaltiesStart = waitingForPenaltiesStart
    self.isFullTime = isFullTime
    self.matchCompleted = matchCompleted
    self.displayState = displayState
    self.isInStoppage = isInStoppage
    self.homeTeamKickingOff = homeTeamKickingOff
    self.homeTeamKickingOffET1 = homeTeamKickingOffET1
    self.matchEvents = matchEvents
    self.penaltyState = penaltyState
    self.timerState = timerState
    self.penaltyStartEventLogged = penaltyStartEventLogged
    self.savedAt = savedAt
    self.pendingCompletion = pendingCompletion
  }
}

private struct EncodedPendingCompletion: Codable {
  var id = UUID()
  var completedAt = Date()
  let match: EncodedMatch
  var events: [EncodedMatchEventRecord] = []
}

private struct EncodedActiveMatchDisplayState: Codable {
  let matchTime: String
  let periodTime: String
  let periodTimeRemaining: String
  let halfTimeRemaining: String
  let halfTimeElapsed: String
  let formattedStoppageTime: String
}

private struct EncodedMatch: Codable {
  let id: UUID
  let scheduledMatchId: UUID?
  let homeTeam: String
  let awayTeam: String
  let homeTeamId: UUID?
  let awayTeamId: UUID?
  let competitionId: UUID?
  let competitionName: String?
  let venueId: UUID?
  let venueName: String?
  let startTime: Date?
  let duration: TimeInterval
  let numberOfPeriods: Int
  let halfTimeLength: TimeInterval
  let extraTimeHalfLength: TimeInterval
  let hasExtraTime: Bool
  let hasPenalties: Bool
  let penaltyInitialRounds: Int
  let homeScore: Int
  let awayScore: Int
  let homeYellowCards: Int
  let awayYellowCards: Int
  let homeRedCards: Int
  let awayRedCards: Int
  let homeSubs: Int
  let awaySubs: Int

  init(
    id: UUID = UUID(),
    scheduledMatchId: UUID? = nil,
    homeTeam: String,
    awayTeam: String,
    homeTeamId: UUID? = nil,
    awayTeamId: UUID? = nil,
    competitionId: UUID? = nil,
    competitionName: String? = nil,
    venueId: UUID? = nil,
    venueName: String? = nil,
    startTime: Date? = nil,
    duration: TimeInterval = 90 * 60,
    numberOfPeriods: Int = 2,
    halfTimeLength: TimeInterval = 15 * 60,
    extraTimeHalfLength: TimeInterval = 15 * 60,
    hasExtraTime: Bool,
    hasPenalties: Bool,
    penaltyInitialRounds: Int = 5,
    homeScore: Int = 0,
    awayScore: Int = 0,
    homeYellowCards: Int = 0,
    awayYellowCards: Int = 0,
    homeRedCards: Int = 0,
    awayRedCards: Int = 0,
    homeSubs: Int = 0,
    awaySubs: Int = 0)
  {
    self.id = id
    self.scheduledMatchId = scheduledMatchId
    self.homeTeam = homeTeam
    self.awayTeam = awayTeam
    self.homeTeamId = homeTeamId
    self.awayTeamId = awayTeamId
    self.competitionId = competitionId
    self.competitionName = competitionName
    self.venueId = venueId
    self.venueName = venueName
    self.startTime = startTime
    self.duration = duration
    self.numberOfPeriods = numberOfPeriods
    self.halfTimeLength = halfTimeLength
    self.extraTimeHalfLength = extraTimeHalfLength
    self.hasExtraTime = hasExtraTime
    self.hasPenalties = hasPenalties
    self.penaltyInitialRounds = penaltyInitialRounds
    self.homeScore = homeScore
    self.awayScore = awayScore
    self.homeYellowCards = homeYellowCards
    self.awayYellowCards = awayYellowCards
    self.homeRedCards = homeRedCards
    self.awayRedCards = awayRedCards
    self.homeSubs = homeSubs
    self.awaySubs = awaySubs
  }
}

private struct EncodedPenaltyShootoutSnapshot: Codable {
  let initialRounds: Int
  let isActive: Bool
  let isDecided: Bool
  let winner: String?
  let firstKicker: String
  let hasChosenFirstKicker: Bool
  let homeTaken: Int
  let homeScored: Int
  let homeResults: [String]
  let homeAttempts: [EncodedPenaltyAttemptDetails]
  let awayTaken: Int
  let awayScored: Int
  let awayResults: [String]
  let awayAttempts: [EncodedPenaltyAttemptDetails]
  let attemptStack: [String]

  init(
    initialRounds: Int = 5,
    isActive: Bool = false,
    isDecided: Bool = false,
    winner: String? = nil,
    firstKicker: String = "Home",
    hasChosenFirstKicker: Bool = false,
    homeTaken: Int = 0,
    homeScored: Int = 0,
    homeResults: [String] = [],
    homeAttempts: [EncodedPenaltyAttemptDetails] = [],
    awayTaken: Int = 0,
    awayScored: Int = 0,
    awayResults: [String] = [],
    awayAttempts: [EncodedPenaltyAttemptDetails] = [],
    attemptStack: [String] = [])
  {
    self.initialRounds = initialRounds
    self.isActive = isActive
    self.isDecided = isDecided
    self.winner = winner
    self.firstKicker = firstKicker
    self.hasChosenFirstKicker = hasChosenFirstKicker
    self.homeTaken = homeTaken
    self.homeScored = homeScored
    self.homeResults = homeResults
    self.homeAttempts = homeAttempts
    self.awayTaken = awayTaken
    self.awayScored = awayScored
    self.awayResults = awayResults
    self.awayAttempts = awayAttempts
    self.attemptStack = attemptStack
  }
}

private struct EncodedPenaltyAttemptDetails: Codable {
  let result: String
  let playerNumber: Int?
  let round: Int
}

private struct EncodedTimerPersistenceState: Codable {
  let periodStartTime: Date?
  let halfTimeStartTime: Date?
  let stoppageStartTime: Date?
  let stoppageAccumulated: TimeInterval
  let isInStoppage: Bool

  init(
    periodStartTime: Date? = nil,
    halfTimeStartTime: Date? = nil,
    stoppageStartTime: Date? = nil,
    stoppageAccumulated: TimeInterval = 0,
    isInStoppage: Bool = false)
  {
    self.periodStartTime = periodStartTime
    self.halfTimeStartTime = halfTimeStartTime
    self.stoppageStartTime = stoppageStartTime
    self.stoppageAccumulated = stoppageAccumulated
    self.isInStoppage = isInStoppage
  }
}

private struct EncodedMatchEventRecord: Codable {}

// MARK: - Penalties Edge Cases

extension RefWatch_Watch_AppUITests {
  @MainActor
  func testPenalty_SwapOrder_And_Undo_Interaction() throws {
    let app = XCUIApplication()
    let previousMisses = (1...7).map { EncodedPenaltyAttemptDetails(result: "missed", playerNumber: nil, round: $0) }
    app.launchEnvironment["REFWATCH_ACTIVE_MATCH_SNAPSHOT_BASE64"] = try encodedSnapshot(
      currentPeriod: 5,
      penaltyState: EncodedPenaltyShootoutSnapshot(
        initialRounds: 10,
        isActive: true,
        hasChosenFirstKicker: true,
        homeTaken: 7,
        homeResults: Array(repeating: "missed", count: 7),
        homeAttempts: previousMisses,
        awayTaken: 7,
        awayResults: Array(repeating: "missed", count: 7),
        awayAttempts: previousMisses,
        attemptStack: (1...7).flatMap { _ in ["Home", "Away"] }),
      homeTeam: "North Harbour Rovers",
      awayTeam: "Westfield Athletic")
    app.launchRefWatch()

    let homeKick = app.buttons["homeScorePenaltyBtn"]
    let awayKick = app.buttons["awayScorePenaltyBtn"]
    let teamToKick = app.staticTexts["penaltyTeamToKick"]
    self.assertPenaltyKicker(homeKick, inactive: awayKick)
    XCTAssertEqual(teamToKick.label, "North Harbour Rovers to kick")
    XCTAssertTrue(app.buttons["penaltyOptionsButton"].isHittable)
    self.attachPenaltyScreen(in: app, named: "Shootout ready")

    self.tapPenaltyControl("homeScorePenaltyBtn", in: app)
    self.tapPenaltyControl("awayMissPenaltyBtn", in: app)
    self.assertPenaltyKicker(homeKick, inactive: awayKick)

    self.tapPenaltyControl("penaltyOptionsButton", in: app)
    self.tapPenaltyOption("Swap Kicking Order", in: app)
    self.assertPenaltyKicker(awayKick, inactive: homeKick)
    XCTAssertEqual(teamToKick.label, "Westfield Athletic to kick")
    self.attachPenaltyScreen(in: app, named: "Shootout order swapped")

    self.tapPenaltyControl("penaltyOptionsButton", in: app)
    self.tapPenaltyOption("Undo Last Kick", in: app)
    self.tapPenaltyControl("awayScorePenaltyBtn", in: app)
    self.assertPenaltyKicker(awayKick, inactive: homeKick)
  }

  @MainActor
  func testSuddenDeath_allowsTheReplyBeforeDeclaringAWinner() throws {
    let app = XCUIApplication()
    let attempts = (1...5).map { EncodedPenaltyAttemptDetails(result: "missed", playerNumber: nil, round: $0) }
    app.launchEnvironment["REFWATCH_ACTIVE_MATCH_SNAPSHOT_BASE64"] = try encodedSnapshot(
      currentPeriod: 5,
      penaltyState: EncodedPenaltyShootoutSnapshot(
        initialRounds: 5,
        isActive: true,
        hasChosenFirstKicker: true,
        homeTaken: 5,
        homeResults: Array(repeating: "missed", count: 5),
        homeAttempts: attempts,
        awayTaken: 5,
        awayResults: Array(repeating: "missed", count: 5),
        awayAttempts: attempts,
        attemptStack: (1...5).flatMap { _ in ["Home", "Away"] }),
      homeTeam: "North Harbour Rovers",
      awayTeam: "Westfield Athletic")
    app.launchRefWatch()
    XCTAssertTrue(app.staticTexts["Sudden Death"].waitForExistence(timeout: 10))
    self.tapPenaltyControl("homeScorePenaltyBtn", in: app)
    self.assertPenaltyKicker(app.buttons["awayMissPenaltyBtn"], inactive: app.buttons["homeScorePenaltyBtn"])
    XCTAssertFalse(app.staticTexts["penaltyWinner"].exists)
    self.attachPenaltyScreen(in: app, named: "Sudden death reply")
    self.tapPenaltyControl("awayMissPenaltyBtn", in: app)
    XCTAssertTrue(app.staticTexts["penaltyWinner"].waitForExistence(timeout: 8))
    XCTAssertEqual(app.staticTexts["penaltyWinner"].label, "Winner · North Harbour Rovers")
    self.attachPenaltyScreen(in: app, named: "Sudden death winner")
  }

  @MainActor
  func testPenalty_FirstKicker_DoubleTap_IsSafe() throws {
    let app = XCUIApplication()
    app.launchEnvironment["REFWATCH_ACTIVE_MATCH_SNAPSHOT_BASE64"] = try encodedSnapshot(
      currentPeriod: 4, waitingForPenaltiesStart: true)
    app.launchRefWatch()

    let firstKicker = app.buttons["firstKickerHomeBtn"]
    XCTAssertTrue(firstKicker.waitForExistence(timeout: 15))
    firstKicker.doubleTap()
    let homeKick = app.buttons["homeScorePenaltyBtn"]
    let awayKick = app.buttons["awayScorePenaltyBtn"]
    self.assertPenaltyKicker(homeKick, inactive: awayKick)
    XCTAssertFalse(app.buttons["awayMissPenaltyBtn"].exists)
    homeKick.doubleTap()
    self.assertPenaltyKicker(awayKick, inactive: homeKick)
    XCTAssertFalse(app.buttons["homeMissPenaltyBtn"].exists)
    XCTAssertEqual(app.staticTexts["homePenaltyTally"].label, "1 scored, 1 taken")
    XCTAssertEqual(app.staticTexts["awayPenaltyTally"].label, "0 scored, 0 taken")
  }
}

extension RefWatch_Watch_AppUITests {
  @discardableResult
  private func tapHomeFirstKicker(in app: XCUIApplication) -> String {
    let button = app.buttons["firstKickerHomeBtn"]
    XCTAssertTrue(button.waitForExistence(timeout: 15), "Expected the Home first-kicker choice")
    let team = button.label
    button.tap()
    return team
  }

  private func tapPenaltyOption(_ label: String, in app: XCUIApplication) {
    let option = app.buttons[label]
    guard option.waitForExistence(timeout: 5) else {
      XCTFail("Could not find penalty action \(label)")
      return
    }
    option.tap()
  }

  private func tapPenaltyControl(_ identifier: String, in app: XCUIApplication) {
    let button = app.buttons[identifier]
    self.waitForPenaltyControl(button)
    button.tap()
  }

  private func assertPenaltyKicker(_ active: XCUIElement, inactive: XCUIElement) {
    self.waitForPenaltyControl(active)
    XCTAssertFalse(inactive.exists)
  }

  private func waitForPenaltyControl(_ button: XCUIElement) {
    XCTAssertTrue(button.waitForExistence(timeout: 10), "Expected the \(button.identifier) penalty control")
    let canTap = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true AND hittable == true"),
      object: button)
    XCTAssertEqual(
      XCTWaiter.wait(for: [canTap], timeout: 5), .completed, "Expected \(button.identifier) to be enabled and hittable")
  }

  private func attachPenaltyScreen(in app: XCUIApplication, named name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    self.add(attachment)
  }

  private func tapStartFlow(in app: XCUIApplication) {
    let startRow = app.buttons["startRow"]
    if self.tapIfExists(startRow, timeout: 3) { return }
    self.tapButtonOrStaticText("Start", in: app, timeout: 3)
  }

  private func tapCreateMatch(in app: XCUIApplication) {
    let createRow = app.buttons["createMatchRow"]
    if self.tapIfExists(createRow, timeout: 3) { return }
    self.tapButtonOrStaticText("Create Match", in: app, timeout: 3)
  }

  private func tapStartMatch(in app: XCUIApplication) {
    let startButton = app.buttons["startMatchButton"]
    for _ in 0..<6 where startButton.isHittable == false {
      app.swipeUp()
    }
    XCTAssertTrue(startButton.waitForExistence(timeout: 3), "Expected Start Match in match settings")
    XCTAssertTrue(startButton.isHittable, "Expected Start Match to be hittable after scrolling")
    startButton.tap()
  }

  private func tapEndCurrentPeriod(in app: XCUIApplication) {
    self.tapFirstAvailable(
      ["End 1st Half", "End 2nd Half", "End ET 1st Half", "End ET 2nd Half", "End Match", "End Half"],
      in: app,
      timeout: 10)
  }

  private func tapAdvanceFromHalfTime(in app: XCUIApplication) {
    self.tapFirstAvailable(["Start Second Half", "End Half-Time", "End Half"], in: app, timeout: 10)
  }

  private func startAndAdvanceFromHalfTime(in app: XCUIApplication) {
    let startHalfTime = app.buttons.matching(
      NSPredicate(format: "identifier == %@ AND label == %@", "timerArea", "Confirm"))
      .firstMatch
    XCTAssertTrue(startHalfTime.waitForExistence(timeout: 15), "Expected the start half-time control")
    var halfTimeStarted = false
    for _ in 0..<3 {
      startHalfTime.tap()
      let disappeared = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "exists == false"),
        object: startHalfTime)
      if XCTWaiter.wait(for: [disappeared], timeout: 3) == .completed {
        halfTimeStarted = true
        break
      }
    }
    XCTAssertTrue(halfTimeStarted, "Expected the start half-time control to dismiss after activation")

    let halfTimeSurface = app.staticTexts.matching(
      NSPredicate(format: "identifier == %@ AND label == %@", "timerArea", "Half Time"))
      .firstMatch
    XCTAssertTrue(halfTimeSurface.waitForExistence(timeout: 10), "Expected the running half-time surface")
    halfTimeSurface.press(forDuration: 1.0)
    self.tapAdvanceFromHalfTime(in: app)
  }

  private func assertIdle(in app: XCUIApplication) {
    XCTAssertTrue(
      app.buttons["startRow"].waitForExistence(timeout: 3)
        || app.staticTexts["Start"].waitForExistence(timeout: 1),
      "Expected the idle Start surface")
  }

  private func completeFullTimeMatch(in app: XCUIApplication) {
    let completeMatch = app.buttons["fullTimeCompleteMatchButton"]
    XCTAssertTrue(completeMatch.waitForExistence(timeout: 15), "Expected the full-time completion surface")
    completeMatch.tap()

    let confirmComplete = app.buttons["Complete"]
    XCTAssertTrue(confirmComplete.waitForExistence(timeout: 15), "Expected the final Complete confirmation")
    confirmComplete.tap()
  }

  @discardableResult
  private func tapIfExists(_ element: XCUIElement, timeout: TimeInterval? = nil) -> Bool {
    if let timeout, element.waitForExistence(timeout: timeout) {
      element.tap()
      return true
    }
    if timeout == nil, element.exists {
      element.tap()
      return true
    }
    return false
  }

  private func tapButtonOrStaticText(_ label: String, in app: XCUIApplication, timeout: TimeInterval? = nil) {
    if self.tapIfExists(app.buttons[label], timeout: timeout) { return }
    _ = self.tapIfExists(app.staticTexts[label], timeout: timeout)
  }

  private func tapFirstAvailable(_ labels: [String], in app: XCUIApplication, timeout: TimeInterval? = nil) {
    let predicate = NSPredicate(format: "identifier IN %@ OR label IN %@", labels, labels)
    let button = app.buttons.matching(predicate).firstMatch
    if self.tapIfExists(button, timeout: timeout) { return }

    let staticText = app.staticTexts.matching(predicate).firstMatch
    if self.tapIfExists(staticText) { return }

    XCTFail("Expected one of: \(labels.joined(separator: ", "))")
  }

  private func toggleSwitchOrStaticText(_ label: String, in app: XCUIApplication) {
    let toggle = app.switches[label]
    for _ in 0..<6 {
      if toggle.exists { break }
      app.swipeUp()
    }
    XCTAssertTrue(toggle.waitForExistence(timeout: 3), "Expected the \(label) switch")

    let previousValue = String(describing: toggle.value)
    toggle.tap()

    let changed = XCTNSPredicateExpectation(
      predicate: NSPredicate { object, _ in
        guard let element = object as? XCUIElement else { return false }
        return String(describing: element.value) != previousValue
      },
      object: toggle)
    XCTAssertEqual(
      XCTWaiter.wait(for: [changed], timeout: 3),
      .completed,
      "Expected the \(label) switch value to change")
  }

  private func confirmYesIfPresent(in app: XCUIApplication, timeout: TimeInterval = 2) {
    _ = self.tapIfExists(app.buttons["Yes"], timeout: timeout)
    _ = self.tapIfExists(app.buttons["lifecycleAlertAcknowledgeButton"], timeout: 2)
  }
}
