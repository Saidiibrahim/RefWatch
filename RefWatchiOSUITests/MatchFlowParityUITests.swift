import XCTest

final class MatchFlowParityUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchRefWatch()
    }

    private func startDefaultMatch(penaltiesEnabled: Bool = false) {
        let startCell = app.cells.staticTexts["Start Match"]
        XCTAssertTrue(startCell.waitForExistence(timeout: 4))
        startCell.tap()

        let startButton = app.buttons["Start Match"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 3))
        if penaltiesEnabled {
            let penalties = app.switches["Penalties"]
            for _ in 0..<5 where !penalties.isHittable { app.swipeUp() }
            XCTAssertTrue(penalties.isHittable)
            XCTAssertEqual(app.switches["Extra Time"].value as? String, "0")
            XCTAssertEqual(penalties.value as? String, "0")
            // The SwiftUI list exposes the entire row as a switch.
            penalties.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            XCTAssertTrue(app.staticTexts["Initial rounds"].waitForExistence(timeout: 4))
            XCTAssertEqual(penalties.value as? String, "1")
        }
        startButton.tap()

        // Kickoff sheet should appear for first half
        let home = app.buttons["homeTeamButton"]
        let away = app.buttons["awayTeamButton"]
        XCTAssertTrue(home.waitForExistence(timeout: 3) || away.waitForExistence(timeout: 3))
        (home.exists ? home : away).tap()
        app.buttons["Start"].tap()

        let timerArea = app.descendants(matching: .any)["timerArea"]
        XCTAssertTrue(timerArea.waitForExistence(timeout: 5))
    }

    func testEndCurrentPeriod_showsConfirmation() {
        startDefaultMatch()

        // Open Actions
        app.navigationBars.buttons["Actions"].tap()

        // Tap End Current Period and expect a confirmation dialog
        let endCell = app.cells.buttons["End Current Period"]
        XCTAssertTrue(endCell.waitForExistence(timeout: 2))
        endCell.tap()

        // Look for the confirmation UI (Yes/No buttons)
        let yes = app.buttons["Yes"]
        let no = app.buttons["No"]
        XCTAssertTrue(yes.waitForExistence(timeout: 2) || no.waitForExistence(timeout: 2))
    }

    func testFinishFromActions_routesToFullTime() {
        startDefaultMatch()

        // Open Actions sheet
        app.navigationBars.buttons["Actions"].tap()

        // Tap Finish Match and expect Full Time screen
        let finishCell = app.cells.buttons["Finish Match"]
        XCTAssertTrue(finishCell.waitForExistence(timeout: 2))
        finishCell.tap()

        // Expect the End Match button on Full Time screen
        let endMatchBtn = app.buttons["End Match"]
        XCTAssertTrue(endMatchBtn.waitForExistence(timeout: 3))
    }

    func testLongPress_onTimer_opensActionsSheet() {
        startDefaultMatch()
        let timerArea = app.descendants(matching: .any)["timerArea"]
        XCTAssertTrue(timerArea.waitForExistence(timeout: 3))
        timerArea.press(forDuration: 0.7)

        // Expect an action from the sheet to be visible
        let goalAction = app.cells.buttons["Record Goal"]
        XCTAssertTrue(goalAction.waitForExistence(timeout: 2))
    }

    func testPauseFromActions_returnsToPausedTimerWithoutAdvanceControl() {
        startDefaultMatch()

        // Pausing dismisses the sheet and returns to the timer's paused controls.
        app.navigationBars.buttons["Actions"].tap()
        let pauseCell = app.cells.buttons["Pause Timer"]
        XCTAssertTrue(pauseCell.waitForExistence(timeout: 2))
        pauseCell.tap()

        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.navigationBars["Match Actions"].waitForNonExistence(timeout: 4))
        app.navigationBars.buttons["Actions"].tap()
        let resume = app.cells.buttons["Resume Timer"]
        XCTAssertTrue(resume.waitForExistence(timeout: 4))
        XCTAssertFalse(app.cells.buttons["Pause Timer"].exists)
        XCTAssertFalse(app.cells.buttons["Start Next Period"].exists)
        resume.tap()
        XCTAssertTrue(app.navigationBars["Match Actions"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Pause"].isHittable)
    }

    func testDismissedSecondHalfKickoff_reopensFromActionsAndStartsPlay() {
        startDefaultMatch()
        advanceToSecondHalfKickoff()

        let kickoff = app.buttons["awayTeamButton"]
        XCTAssertTrue(kickoff.waitForExistence(timeout: 5))
        kickoff.swipeDown(velocity: .fast)
        XCTAssertTrue(kickoff.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Second Half Kickoff"].isHittable)
        XCTAssertFalse(app.buttons["Start"].exists)
        app.navigationBars.buttons["Actions"].tap()
        let reopen = app.cells.buttons["Second Half Kickoff"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 4))
        XCTAssertFalse(app.cells.buttons["Start Next Period"].exists)
        XCTAssertFalse(app.cells.buttons["Resume Timer"].exists)
        reopen.tap()
        XCTAssertTrue(kickoff.waitForExistence(timeout: 5))
        kickoff.tap()
        app.buttons["Start"].tap()
        XCTAssertTrue(kickoff.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Second Half"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Pause"].isHittable)
    }

    func testPenaltiesWithoutExtraTime_resumeUndoAndSaveOneMatch() {
        startDefaultMatch(penaltiesEnabled: true)
        advanceToSecondHalfKickoff()
        tapEnabled(app.buttons["awayTeamButton"])
        tapEnabled(app.buttons["Start"])
        XCTAssertTrue(app.buttons["awayTeamButton"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Second Half"].waitForExistence(timeout: 5))
        endCurrentPeriod()

        let firstKicker = app.buttons["firstKickerHomeBtn"]
        tapEnabled(firstKicker)
        XCTAssertTrue(firstKicker.waitForNonExistence(timeout: 5))
        let homeScore = app.buttons["homeScorePenaltyBtn"]
        let awayMiss = app.buttons["awayMissPenaltyBtn"]
        let end = app.buttons["endShootoutButton"]
        let winner = app.staticTexts["penaltyWinner"]
        XCTAssertTrue(homeScore.waitForExistence(timeout: 5))
        XCTAssertTrue(homeScore.isEnabled)
        XCTAssertFalse(awayMiss.exists && awayMiss.isEnabled)
        XCTAssertFalse(end.exists && end.isEnabled)
        attachShootoutScreenshot("Shootout ready")

        tapEnabled(homeScore)
        tapEnabled(app.navigationBars.buttons["Close"])
        XCTAssertTrue(homeScore.waitForNonExistence(timeout: 5))
        let resume = app.buttons["Resume Shootout"]
        tapEnabled(resume)
        XCTAssertTrue(awayMiss.waitForExistence(timeout: 5))
        tapEnabled(app.navigationBars.buttons["Close"])
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        tapEnabled(app.navigationBars["Match Timer"].buttons.firstMatch)
        let active = app.descendants(matching: .any)["resumeActiveMatch"].firstMatch
        XCTAssertTrue(active.waitForExistence(timeout: 5))
        XCTAssertFalse(app.cells.staticTexts["Start Match"].exists)
        tapEnabled(active)
        XCTAssertFalse(firstKicker.exists)
        XCTAssertTrue(awayMiss.waitForExistence(timeout: 5))
        XCTAssertFalse(homeScore.exists && homeScore.isEnabled)
        tapEnabled(awayMiss)

        for _ in 0..<2 {
            tapEnabled(homeScore)
            tapEnabled(awayMiss)
        }
        XCTAssertTrue(winner.waitForExistence(timeout: 5))
        XCTAssertTrue(winner.label.contains("Home"))
        XCTAssertTrue(end.isEnabled)

        tapEnabled(app.buttons["undoPenaltyButton"])
        XCTAssertTrue(winner.waitForNonExistence(timeout: 5))
        XCTAssertFalse(end.exists && end.isEnabled)
        XCTAssertFalse(homeScore.exists && homeScore.isEnabled)
        tapEnabled(awayMiss)
        XCTAssertTrue(winner.waitForExistence(timeout: 5))
        attachShootoutScreenshot("Shootout decided")

        tapEnabled(end)
        XCTAssertTrue(app.navigationBars["Full Time"].waitForExistence(timeout: 5))
        tapEnabled(app.buttons["End Match"])
        tapEnabled(app.alerts["End Match"].buttons["End"])
        tapEnabled(app.buttons["See All History"])
        let results = app.cells.staticTexts.matching(identifier: "Home vs Away")
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(results.count, 1)
    }

    private func advanceToSecondHalfKickoff() {
        endCurrentPeriod()
        let halftime = app.buttons["Start Half‑time"]
        XCTAssertTrue(halftime.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Start"].exists)
        tapEnabled(halftime)
        tapEnabled(app.buttons["End Half‑time"])
        tapEnabled(app.buttons["Yes"])
    }

    private func endCurrentPeriod() {
        tapEnabled(app.navigationBars.buttons["Actions"])
        tapEnabled(app.cells.buttons["End Current Period"])
        tapEnabled(app.buttons["Yes"])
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
