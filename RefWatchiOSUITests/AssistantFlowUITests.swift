import XCTest

final class AssistantFlowUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUp() {
    super.setUp()
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchRefWatch()
    XCTAssertTrue(app.tabBars.buttons["Assistant"].waitForExistence(timeout: 10))
  }

  func testAssistantTabNavigationAndStubReply() throws {
    let assistantTab = app.tabBars.buttons["Assistant"]
    assistantTab.tap()

    XCTAssertTrue(app.navigationBars["Assistant"].waitForExistence(timeout: 5))

    let fallbackBanner = app.staticTexts["Assistant proxy unavailable — using demo replies."]
    XCTAssertTrue(
      fallbackBanner.waitForExistence(timeout: 5),
      "Current simulator builds should surface the stub banner until a server-backed assistant session is available.")

    let prompt = app.descendants(matching: .any)["assistant.prompt"]
    XCTAssertTrue(prompt.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["assistant.send"].exists)

    prompt.tap()
    prompt.typeText("What do you see?")

    let sendButton = app.buttons["assistant.send"]
    XCTAssertTrue(sendButton.waitForExistence(timeout: 5))
    sendButton.tap()

    XCTAssertTrue(app.staticTexts["What do you see?"].waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "You said:"))
        .firstMatch
        .waitForExistence(timeout: 10),
      "The stub assistant should render a streamed reply after send.")
    XCTAssertFalse(app.buttons["assistant.send"].waitForExistence(timeout: 2))
  }

  func testAssistantSendStateTogglesWithTextInput() throws {
    app.tabBars.buttons["Assistant"].tap()
    XCTAssertTrue(app.navigationBars["Assistant"].waitForExistence(timeout: 5))

    let prompt = app.descendants(matching: .any)["assistant.prompt"]
    XCTAssertTrue(prompt.waitForExistence(timeout: 5))

    XCTAssertFalse(app.buttons["assistant.send"].exists)

    prompt.tap()
    prompt.typeText("Send-state check")

    let sendButton = app.buttons["assistant.send"]
    XCTAssertTrue(sendButton.waitForExistence(timeout: 5))
    sendButton.tap()

    XCTAssertTrue(app.staticTexts["Send-state check"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["assistant.send"].waitForExistence(timeout: 2))
  }

  func testAssistantAttachmentOpensPhotoPickerAndCanBeCancelled() {
    app.tabBars.buttons["Assistant"].tap()
    XCTAssertTrue(app.navigationBars["Assistant"].waitForExistence(timeout: 5))

    let plusButton = app.buttons["assistant.attachImage"]
    XCTAssertTrue(
      plusButton.waitForExistence(timeout: 5),
      "The assistant attachment entry point must remain accessible by its stable identifier.")

    plusButton.tap()

    // PhotosPicker can be presented as a remote view controller without a SwiftUI sheet.
    let closePicker = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch
    XCTAssertTrue(closePicker.waitForExistence(timeout: 8))
    closePicker.tap()
    XCTAssertTrue(closePicker.waitForNonExistence(timeout: 5))
    XCTAssertTrue(plusButton.isHittable)
    XCTAssertFalse(app.buttons["assistant.send"].exists)
  }
}
