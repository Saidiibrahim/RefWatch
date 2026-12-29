import XCTest

final class MatchFlowParityUITests: XCTestCase {
  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    self.app = XCUIApplication()
    self.app.launchRefWatch()
  }

  private func startDefaultMatch(penaltiesEnabled: Bool = false) {
    let startCell = self.app.cells.staticTexts["Start Match"]
    XCTAssertTrue(startCell.waitForExistence(timeout: 4))
    startCell.tap()

    let startButton = self.app.buttons["Start Match"]
    XCTAssertTrue(startButton.waitForExistence(timeout: 3))
    if penaltiesEnabled {
      let penalties = self.app.switches["Penalties"]
      // SwiftUI exposes both the form row and its native switch on some runtimes.
      let control = penalties.descendants(matching: .switch).firstMatch
      var toggle: XCUIElement {
        control.exists ? control : penalties
      }
      for _ in 0..<5 {
        if toggle.isHittable {
          break
        }
        self.app.swipeUp()
      }
      XCTAssertEqual(self.app.switches["Extra Time"].value as? String, "0")
      XCTAssertEqual(penalties.value as? String, "0")
      self.tapEnabled(toggle)
      let switchedOn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: penalties)
      wait(for: [switchedOn], timeout: 4)
      XCTAssertEqual(self.app.switches["Extra Time"].value as? String, "0")
      XCTAssertTrue(self.app.staticTexts["Initial rounds"].waitForExistence(timeout: 4))
    }
    startButton.tap()

    // Kickoff sheet should appear for first half
    let home = self.app.buttons["homeTeamButton"]
    let away = self.app.buttons["awayTeamButton"]
    XCTAssertTrue(home.waitForExistence(timeout: 3) || away.waitForExistence(timeout: 3))
    (home.exists ? home : away).tap()
    self.app.buttons["Start"].tap()

    let timerArea = self.app.descendants(matching: .any)["timerArea"]
    XCTAssertTrue(timerArea.waitForExistence(timeout: 5))
  }

  func testEndCurrentPeriod_showsConfirmation() {
    self.startDefaultMatch()

    // Open Actions
    self.app.navigationBars.buttons["Actions"].tap()

    // Tap End Current Period and expect a confirmation dialog
    let endCell = self.app.cells.buttons["End Current Period"]
    XCTAssertTrue(endCell.waitForExistence(timeout: 2))
    endCell.tap()

    // Look for the confirmation UI (Yes/No buttons)
    let yes = self.app.buttons["Yes"]
    let no = self.app.buttons["No"]
    XCTAssertTrue(yes.waitForExistence(timeout: 2) || no.waitForExistence(timeout: 2))
  }

  func testFinishFromActions_routesToFullTime() {
    self.startDefaultMatch()

    // Open Actions sheet
    self.app.navigationBars.buttons["Actions"].tap()

    // Tap Finish Match and expect Full Time screen
    let finishCell = self.app.cells.buttons["Finish Match"]
    XCTAssertTrue(finishCell.waitForExistence(timeout: 2))
    finishCell.tap()

    // Expect the End Match button on Full Time screen
    let endMatchBtn = self.app.buttons["End Match"]
    XCTAssertTrue(endMatchBtn.waitForExistence(timeout: 3))
  }

  func testLongPress_onTimer_opensActionsSheet() {
    self.startDefaultMatch()
    let timerArea = self.app.descendants(matching: .any)["timerArea"]
    XCTAssertTrue(timerArea.waitForExistence(timeout: 3))
    timerArea.press(forDuration: 0.7)

    // Expect an action from the sheet to be visible
    let goalAction = self.app.cells.buttons["Record Goal"]
    XCTAssertTrue(goalAction.waitForExistence(timeout: 2))
  }

  func testPauseFromActions_returnsToPausedTimerWithoutAdvanceControl() {
    self.startDefaultMatch()

    // Pausing dismisses the sheet and returns to the timer's paused controls.
    self.app.navigationBars.buttons["Actions"].tap()
    let pauseCell = self.app.cells.buttons["Pause Timer"]
    XCTAssertTrue(pauseCell.waitForExistence(timeout: 2))
    pauseCell.tap()

    XCTAssertTrue(self.app.buttons["Resume"].waitForExistence(timeout: 3))
    XCTAssertTrue(self.app.navigationBars["Match Actions"].waitForNonExistence(timeout: 4))
    self.app.navigationBars.buttons["Actions"].tap()
    let resume = self.app.cells.buttons["Resume Timer"]
    XCTAssertTrue(resume.waitForExistence(timeout: 4))
    XCTAssertFalse(self.app.cells.buttons["Pause Timer"].exists)
    XCTAssertFalse(self.app.cells.buttons["Start Next Period"].exists)
    resume.tap()
    XCTAssertTrue(self.app.navigationBars["Match Actions"].waitForNonExistence(timeout: 4))
    XCTAssertTrue(self.app.buttons["Pause"].isHittable)
  }

  func testDismissedSecondHalfKickoff_reopensFromActionsAndStartsPlay() {
    self.startDefaultMatch()
    self.advanceToSecondHalfKickoff()

    let kickoff = self.app.buttons["awayTeamButton"]
    XCTAssertTrue(kickoff.waitForExistence(timeout: 5))
    kickoff.swipeDown(velocity: .fast)
    XCTAssertTrue(kickoff.waitForNonExistence(timeout: 5))
    XCTAssertTrue(self.app.buttons["Second Half Kickoff"].isHittable)
    XCTAssertFalse(self.app.buttons["Start"].exists)
    self.app.navigationBars.buttons["Actions"].tap()
    let reopen = self.app.cells.buttons["Second Half Kickoff"]
    XCTAssertTrue(reopen.waitForExistence(timeout: 4))
    XCTAssertFalse(self.app.cells.buttons["Start Next Period"].exists)
    XCTAssertFalse(self.app.cells.buttons["Resume Timer"].exists)
    reopen.tap()
    XCTAssertTrue(kickoff.waitForExistence(timeout: 5))
    kickoff.tap()
    self.app.buttons["Start"].tap()
    XCTAssertTrue(kickoff.waitForNonExistence(timeout: 4))
    XCTAssertTrue(self.app.staticTexts["Second Half"].waitForExistence(timeout: 4))
    XCTAssertTrue(self.app.buttons["Pause"].isHittable)
  }

  func testPenaltiesWithoutExtraTime_resumeUndoAndSaveOneMatch() {
    self.startDefaultMatch(penaltiesEnabled: true)
    self.advanceToSecondHalfKickoff()
    self.tapEnabled(self.app.buttons["awayTeamButton"])
    self.tapEnabled(self.app.buttons["Start"])
    XCTAssertTrue(self.app.buttons["awayTeamButton"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(self.app.staticTexts["Second Half"].waitForExistence(timeout: 5))
    self.endCurrentPeriod()

    let firstKicker = self.app.buttons["firstKickerHomeBtn"]
    self.tapEnabled(firstKicker)
    XCTAssertTrue(firstKicker.waitForNonExistence(timeout: 5))
    let homeScore = self.app.buttons["homeScorePenaltyBtn"]
    let awayMiss = self.app.buttons["awayMissPenaltyBtn"]
    let end = self.app.buttons["endShootoutButton"]
    let winner = self.app.staticTexts["penaltyWinner"]
    XCTAssertTrue(homeScore.waitForExistence(timeout: 5))
    XCTAssertTrue(homeScore.isEnabled)
    XCTAssertFalse(awayMiss.exists && awayMiss.isEnabled)
    XCTAssertFalse(end.exists && end.isEnabled)
    self.attachShootoutScreenshot("Shootout ready")

    self.tapEnabled(homeScore)
    self.tapEnabled(self.app.navigationBars.buttons["Close"])
    XCTAssertTrue(homeScore.waitForNonExistence(timeout: 5))
    let resume = self.app.buttons["Resume Shootout"]
    self.tapEnabled(resume)
    XCTAssertTrue(awayMiss.waitForExistence(timeout: 5))
    self.tapEnabled(self.app.navigationBars.buttons["Close"])
    XCTAssertTrue(resume.waitForExistence(timeout: 5))
    self.tapEnabled(self.app.navigationBars["Match Timer"].buttons.firstMatch)
    let active = self.app.descendants(matching: .any)["resumeActiveMatch"].firstMatch
    XCTAssertTrue(active.waitForExistence(timeout: 5))
    XCTAssertFalse(self.app.cells.staticTexts["Start Match"].exists)
    self.tapEnabled(active)
    XCTAssertFalse(firstKicker.exists)
    XCTAssertTrue(awayMiss.waitForExistence(timeout: 5))
    XCTAssertFalse(homeScore.exists && homeScore.isEnabled)
    self.tapEnabled(awayMiss)

    for _ in 0..<2 {
      self.tapEnabled(homeScore)
      self.tapEnabled(awayMiss)
    }
    XCTAssertTrue(winner.waitForExistence(timeout: 5))
    XCTAssertTrue(winner.label.contains("Home"))
    XCTAssertTrue(end.isEnabled)

    self.tapEnabled(self.app.buttons["undoPenaltyButton"])
    XCTAssertTrue(winner.waitForNonExistence(timeout: 5))
    XCTAssertFalse(end.exists && end.isEnabled)
    XCTAssertFalse(homeScore.exists && homeScore.isEnabled)
    self.tapEnabled(awayMiss)
    XCTAssertTrue(winner.waitForExistence(timeout: 5))
    self.attachShootoutScreenshot("Shootout decided")

    self.tapEnabled(end)
    XCTAssertTrue(self.app.navigationBars["Full Time"].waitForExistence(timeout: 5))
    self.tapEnabled(self.app.buttons["End Match"])
    self.tapEnabled(self.app.alerts["End Match"].buttons["End"])
    self.tapEnabled(self.app.buttons["See All History"])
    let results = self.app.cells.staticTexts.matching(identifier: "Home vs Away")
    XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(results.count, 1)
  }

  private func advanceToSecondHalfKickoff() {
    self.endCurrentPeriod()
    let halftime = self.app.buttons["Start Half‑time"]
    XCTAssertTrue(halftime.waitForExistence(timeout: 5))
    XCTAssertFalse(self.app.buttons["Start"].exists)
    self.tapEnabled(halftime)
    self.tapEnabled(self.app.buttons["End Half‑time"])
    self.tapEnabled(self.app.buttons["Yes"])
  }

  private func endCurrentPeriod() {
    self.tapEnabled(self.app.navigationBars.buttons["Actions"])
    self.tapEnabled(self.app.cells.buttons["End Current Period"])
    self.tapEnabled(self.app.buttons["Yes"])
  }

  private func tapEnabled(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(button.waitForExistence(timeout: 5), "Expected \(button)", file: file, line: line)
    XCTAssertTrue(button.isHittable, "Expected \(button) to be reachable", file: file, line: line)
    XCTAssertTrue(button.isEnabled, "Expected \(button) to be enabled", file: file, line: line)
    button.tap()
  }

  private func attachShootoutScreenshot(_ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
