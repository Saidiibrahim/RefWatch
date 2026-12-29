import Foundation
import SwiftData
import XCTest
@testable import RefWatchiOS

@MainActor
final class IOSAccountStorageTests: XCTestCase {
  func testAccountStore_whenSwitchingAccounts_keepsTheirRecordsSeparateAndDurable() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let environment = try BackendEnvironment(
      baseURL: XCTUnwrap(URL(string: "https://api.refwatch.test")), workOSClientId: "client_Test")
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

  func testDeletionMarkersAreScopedByAccountAndCollection() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (first, _) = try IOSAccountStack.makeAccountStore(scope: "a", rootDirectory: root)
    let (second, _) = try IOSAccountStack.makeAccountStore(scope: "b", rootDirectory: root)
    let id = UUID()
    let descriptor = FetchDescriptor<PendingCollectionDeletion>()
    let context = ModelContext(first)
    for component in ["schedule", "venue_library", "competition_library", "team_library"] {
      context.insert(PendingCollectionDeletion(collection: component, rowID: id))
    }
    try context.save()

    let store = CollectionSyncStore<ScheduledMatchRecord>(
      component: "schedule", context: context, find: { _ in nil }, publish: {})
    try store.confirmDeletion(id: id)
    let rows = try ModelContext(first).fetch(descriptor)
    XCTAssertEqual(Set(rows.map(\.collection)), ["team_library", "venue_library", "competition_library"])
    XCTAssertEqual(Set(rows.map(\.rowID)), [id])
    XCTAssertEqual(try ModelContext(second).fetchCount(descriptor), 0)
  }

  func testAddingDeletionMarkersPreservesAnExistingAccountDatabase() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("RefWatchAccounts/pilot")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let owner = UUID()
    do {
      let original = Schema([
        CompletedMatchRecord.self, JournalEntryRecord.self, TeamRecord.self,
        PlayerRecord.self, TeamOfficialRecord.self, ScheduledMatchRecord.self,
        CompetitionRecord.self, VenueRecord.self,
      ])
      let configuration = ModelConfiguration(
        schema: original, url: directory.appendingPathComponent("RefWatch.store"), cloudKitDatabase: .none)
      let database = try ModelContainer(for: original, configurations: [configuration])
      let store = SwiftDataTeamLibraryStore(
        container: database, auth: WorkOSAuthController.previewSignedIn(userId: owner.uuidString))
      _ = try store.createTeam(name: "Pending edit", shortName: nil, division: nil)
    }

    let (reopened, _) = try IOSAccountStack.makeAccountStore(scope: "pilot", rootDirectory: root)
    let context = ModelContext(reopened)
    let team = try XCTUnwrap(context.fetch(FetchDescriptor<TeamRecord>()).first)
    XCTAssertEqual(team.name, "Pending edit")
    XCTAssertEqual(team.ownerSupabaseId, owner.uuidString)
    XCTAssertTrue(team.needsRemoteSync)
    XCTAssertEqual(try context.fetchCount(FetchDescriptor<PendingCollectionDeletion>()), 0)
  }
}
