import XCTest
@testable import RefWatch_Watch_App

final class WatchAppGroupTests: XCTestCase {
  func testAppGroup_whenWidgetIsEmbedded_usesTheWatchContainer() throws {
    let group = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "APP_GROUP_ID") as? String)
    XCTAssertTrue(group.hasPrefix("group."))
    XCTAssertEqual(group, LiveActivityStateStore.defaultAppGroupId)
    XCTAssertNotNil(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group))

    let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
    let widget = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("RefWatchWidgetsExtension.appex")))
    XCTAssertEqual(widget.object(forInfoDictionaryKey: "APP_GROUP_ID") as? String, group)
  }
}
