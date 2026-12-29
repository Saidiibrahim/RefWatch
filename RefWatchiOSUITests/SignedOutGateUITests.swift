import XCTest

final class SignedOutGateUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  func testGate_whenSignedOut_opensOneSignInActionAndRecoversFromFailure() {
    let app = XCUIApplication()
    app.launchRefWatch(authState: "signed_out")
    XCTAssertTrue(app.staticTexts["Ready for kick-off?"].waitForExistence(timeout: 5))
    let invitation = NSPredicate(format: "label CONTAINS %@", "on your invitation")
    XCTAssertTrue(app.staticTexts.containing(invitation).firstMatch.exists)
    XCTAssertFalse(app.buttons["Create Account"].exists)
    let signIn = app.buttons.matching(identifier: "Sign In")
    XCTAssertEqual(signIn.count, 1)

    // The UI test adapter always fails locally and never opens a real browser.
    signIn.firstMatch.tap()
    XCTAssertTrue(app.staticTexts["signInError"].waitForExistence(timeout: 5))
    XCTAssertTrue(signIn.firstMatch.isEnabled)
    XCTAssertFalse(app.buttons["Continue to Sign In"].exists)
    XCTAssertFalse(app.tabBars.firstMatch.exists)
  }

  func testGate_withAccessibilityType_keepsSignInReachable() {
    let app = XCUIApplication()
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    app.launchRefWatch(authState: "signed_out")
    let action = app.buttons["Sign In"]
    XCTAssertTrue(action.waitForExistence(timeout: 5))
    for _ in 0..<4 where !action.isHittable { app.swipeUp() }
    XCTAssertTrue(action.isHittable)
    action.tap()
    XCTAssertTrue(app.staticTexts["signInError"].waitForExistence(timeout: 5))
  }
}
