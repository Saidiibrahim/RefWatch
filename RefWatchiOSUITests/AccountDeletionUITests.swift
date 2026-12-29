import XCTest

final class AccountDeletionUITests: XCTestCase {
  func testDeleteAccountConfirmation_whenConfirmedShowsReceiptAndSignsOut() {
    let app = XCUIApplication()
    app.launchRefWatch(authState: "signed_in")
    app.tabBars.buttons["Settings"].tap()
    let deleteButton = app.buttons["Delete Account"]
    XCTAssertTrue(deleteButton.waitForExistence(timeout: 5))

    deleteButton.tap()
    let confirmation = app.alerts["Delete Your Account?"]
    XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
    let message = confirmation.staticTexts.containing(NSPredicate(
      format: "label CONTAINS %@",
      "Deletion is expected within 7 days."))
    XCTAssertTrue(message.firstMatch.exists)
    let confirm = confirmation.buttons["Request Account Deletion"]
    confirmation.buttons["Cancel"].tap()
    XCTAssertFalse(confirmation.exists)
    XCTAssertTrue(deleteButton.exists)

    deleteButton.tap()
    confirm.tap()
    XCTAssertTrue(app.staticTexts["Account Deletion Requested"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["deletionRequestDate"].exists)
    app.buttons["Done"].tap()
    XCTAssertTrue(app.buttons["Sign In"].waitForExistence(timeout: 5))
  }
}
