import XCTest

final class MatchFlowParityUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchRefWatch()
    }

    private func startDefaultMatch() {
        let startCell = app.cells.staticTexts["Start Match"]
        XCTAssertTrue(startCell.waitForExistence(timeout: 4))
        startCell.tap()

        let startButton = app.buttons["Start Match"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 3))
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
        app.navigationBars.buttons["Actions"].tap()
        let end = app.cells.buttons["End Current Period"]
        XCTAssertTrue(end.waitForExistence(timeout: 4))
        end.tap()
        let yes = app.buttons["Yes"]
        XCTAssertTrue(yes.waitForExistence(timeout: 4))
        yes.tap()
        let halftime = app.buttons["Start Half‑time"]
        XCTAssertTrue(halftime.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Start"].exists)
        halftime.tap()
        let finishBreak = app.buttons["End Half‑time"]
        XCTAssertTrue(finishBreak.waitForExistence(timeout: 4))
        finishBreak.tap()
        XCTAssertTrue(yes.waitForExistence(timeout: 4))
        yes.tap()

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
}
