import Foundation
import SwiftData
import XCTest
@testable import RefWatchiOS

@MainActor
final class IOSAccountStorageTests: XCTestCase {
  func testAccountStore_whenSwitchingAccounts_keepsTheirRecordsSeparateAndDurable() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let environment = BackendEnvironment(
      baseURL: URL(string: "https://api.refwatch.test")!, workOSClientId: "client_Test")
    let firstOwner = UUID()
    let secondOwner = UUID()
    let firstScope = environment.accountScope(for: firstOwner)
    let secondScope = environment.accountScope(for: secondOwner)
    let (first, firstDirectory) = try IOSAccountStack.makeAccountStore(scope: firstScope, rootDirectory: root)
    let (second, secondDirectory) = try IOSAccountStack.makeAccountStore(scope: secondScope, rootDirectory: root)
    let firstStore = SwiftDataTeamLibraryStore(
      container: first, auth: WorkOSAuthController.previewSignedIn(userId: firstOwner.uuidString))
    let secondStore = SwiftDataTeamLibraryStore(
      container: second, auth: WorkOSAuthController.previewSignedIn(userId: secondOwner.uuidString))
    _ = try firstStore.createTeam(name: "Account A Team", shortName: nil, division: nil)

    XCTAssertNotEqual(firstDirectory, secondDirectory)
    XCTAssertTrue(try secondStore.loadAllTeams().isEmpty)

    let (reopened, reopenedDirectory) = try IOSAccountStack.makeAccountStore(scope: firstScope, rootDirectory: root)
    let reopenedStore = SwiftDataTeamLibraryStore(
      container: reopened, auth: WorkOSAuthController.previewSignedIn(userId: firstOwner.uuidString))
    XCTAssertEqual(reopenedDirectory, firstDirectory)
    XCTAssertEqual(try reopenedStore.loadAllTeams().map(\.name), ["Account A Team"])
  }

  func testScheduleBacklog_whenSwitchingAccounts_doesNotReadAnotherAccountOrLegacyDeletions() throws {
    let suiteName = "IOSAccountStorageTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let legacy = BackendScheduleSyncBacklogStore(defaults: defaults)
    let first = BackendScheduleSyncBacklogStore(defaults: defaults, scope: "accountA")
    let second = BackendScheduleSyncBacklogStore(defaults: defaults, scope: "accountB")
    let firstDeletion = UUID()
    let legacyDeletion = UUID()
    legacy.addPendingDeletion(id: legacyDeletion)
    first.addPendingDeletion(id: firstDeletion)

    XCTAssertEqual(first.loadPendingDeletionIDs(), [firstDeletion])
    XCTAssertEqual(legacy.loadPendingDeletionIDs(), [legacyDeletion])
    XCTAssertTrue(second.loadPendingDeletionIDs().isEmpty)
  }
}
