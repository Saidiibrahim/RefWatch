import Foundation
import RefWatchCore
import SwiftData
import XCTest
@testable import RefWatchiOS

@MainActor
final class CollectionSyncQueueTests: XCTestCase {
  private typealias Queue = CollectionSyncQueue<VenueRecord>
  private typealias Store = CollectionSyncStore<VenueRecord>
  private let owner = UUID()
  private let start = Date(timeIntervalSince1970: 25000)

  func testRetryDelay_whenServiceUnavailable_backsOffAndCapsWithoutRetryingValidation() {
    let unavailable = BackendAPIError.server(status: 503, message: nil)
    XCTAssertEqual(
      (1...9).compactMap { Queue.retryDelay(after: unavailable, failures: $0) },
      [5, 10, 20, 40, 80, 160, 300, 300, 300])
    for status in [408, 429, 500, 502] {
      XCTAssertEqual(Queue.retryDelay(after: BackendAPIError.server(status: status, message: nil), failures: 1), 5)
    }
    for status in [400, 401, 403, 404, 409, 422] {
      XCTAssertNil(Queue.retryDelay(after: BackendAPIError.server(status: status, message: nil), failures: 1))
    }
    XCTAssertNil(Queue.retryDelay(after: BackendAPIError.validation(message: nil, details: nil), failures: 1))
  }

  func testRefresh_whenTransientWriteFails_pullsWhileWaitingForRetry() async throws {
    let (auth, local) = try makeStore()
    let venue = try local.create(name: "Waiting", city: nil, country: nil)
    let notifications = NotificationCenter()
    let diagnostics = SyncDiagnosticsCenter(center: notifications)
    var instant = self.start
    let queue = Queue(
      store: syncStore(local),
      auth: auth,
      notifications: notifications,
      dateProvider: { instant },
      now: { instant })
    var attempts = 0
    var pulls = 0
    queue.start(
      upload: { _, _ in
        attempts += 1
        if attempts < 3 {
          throw BackendAPIError.server(status: 503, message: nil)
        }
        return instant
      },
      delete: { _ in XCTFail("Unexpected deletion") },
      pull: { _, _ in pulls += 1 })

    try await queue.refresh()
    XCTAssertEqual(attempts, 1)
    XCTAssertEqual(pulls, 1)
    XCTAssertEqual(diagnostics.venueStatus.nextRetry, self.start.addingTimeInterval(5))
    XCTAssertTrue(venue.needsRemoteSync)
    XCTAssertFalse(diagnostics.showBanner)
    instant = self.start.addingTimeInterval(4)
    try await queue.refresh()
    XCTAssertEqual(attempts, 1)
    XCTAssertEqual(pulls, 2)
    instant = self.start.addingTimeInterval(5)
    try await queue.refresh()
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(diagnostics.venueStatus.nextRetry, self.start.addingTimeInterval(15))
    instant = self.start.addingTimeInterval(15)
    try await queue.refresh()
    XCTAssertEqual(attempts, 3)
    XCTAssertFalse(venue.needsRemoteSync)
    XCTAssertEqual(diagnostics.venueStatus.pendingPushes, 0)
    XCTAssertNil(diagnostics.venueStatus.nextRetry)
  }

  func testDelete_whenUnknown404_pausesUntilManualRetryAndDoesNotExposeProviderMessage() async throws {
    let (auth, local) = try makeStore()
    let store = self.syncStore(local)
    let removed = UUID()
    try store.delete([removed], owner: self.owner)
    let notifications = NotificationCenter()
    let diagnostics = SyncDiagnosticsCenter(center: notifications)
    let queue = Queue(store: store, auth: auth, notifications: notifications, dateProvider: Date.init)
    var attempts = 0
    queue.start(
      upload: { _, _ in throw BackendAPIError.invalidRequest },
      delete: { id in
        XCTAssertEqual(id, removed)
        attempts += 1
        throw BackendAPIError.server(
          status: 404,
          message: attempts == 1 ? "internal-route-detail" : "not_found")
      },
      pull: { _, _ in })
    try await queue.refresh(retryBlocked: false)
    XCTAssertEqual(try store.pending(for: self.owner).deletes, [removed])
    XCTAssertEqual(diagnostics.venueStatus.pendingDeletions, 1)
    XCTAssertNil(diagnostics.venueStatus.nextRetry)
    XCTAssertTrue(diagnostics.showBanner)
    XCTAssertFalse(try XCTUnwrap(diagnostics.lastErrorMessage).contains("internal-route-detail"))
    try await queue.refresh(retryBlocked: false)
    XCTAssertEqual(attempts, 1)
    try await queue.refresh()
    XCTAssertEqual(attempts, 2)
    XCTAssertTrue(try store.pending(for: self.owner).deletes.isEmpty)
  }

  func testDelete_whenDatabaseSaveFails_rollsBackBothRowAndIntent() throws {
    let (_, local) = try makeStore()
    let record = try local.create(name: "Must remain", city: nil, country: nil)
    let id = record.id
    let store = self.syncStore(local, persist: { throw CocoaError(.fileWriteOutOfSpace) })
    XCTAssertThrowsError(try store.delete([id], owner: self.owner))
    XCTAssertFalse(local.context.hasChanges)
    XCTAssertEqual(try local.fetchVenue(id: id)?.name, "Must remain")
    XCTAssertTrue(try store.pending(for: self.owner).deletes.isEmpty)
    let readback = ModelContext(local.context.container)
    XCTAssertEqual(try readback.fetchCount(FetchDescriptor<VenueRecord>()), 1)
    XCTAssertEqual(try readback.fetchCount(FetchDescriptor<PendingCollectionDeletion>()), 0)
  }

  func testUpload_whenReceiptPredatesSavedVersion_keepsLocalEditDirty() throws {
    let (_, local) = try makeStore()
    let record = try local.create(name: "Original", city: nil, country: nil)
    let store = self.syncStore(local)
    try store.confirmUpload(record, updatedAt: self.start, now: self.start)
    record.name = "Edited"
    try local.update(record)
    XCTAssertThrowsError(try store.confirmUpload(record, updatedAt: self.start.addingTimeInterval(-1), now: self.start))
    XCTAssertTrue(record.needsRemoteSync)
    XCTAssertEqual(record.name, "Edited")
    XCTAssertEqual(record.remoteUpdatedAt, self.start)
  }

  func testPull_whenSaveFails_rollsBackAndRetriesFromPreviousCursor() throws {
    let (_, local) = try makeStore()
    var reject = true
    var snapshots = 0
    let store = Store(
      component: "venue_library",
      context: local.context,
      find: local.fetchVenue(id:),
      publish: { snapshots += 1 },
      persist: {
        if reject {
          throw CocoaError(.fileWriteOutOfSpace)
        }
        try local.context.save()
      })
    let row = VenueRemoteContract.RemoteVenue(
      id: UUID(),
      ownerId: self.owner,
      name: "Ground",
      city: nil,
      country: nil,
      latitude: nil,
      longitude: nil,
      createdAt: self.start,
      updatedAt: self.start)
    func merge() throws {
      try store.merge(
        [row],
        owner: self.owner,
        insert: { value in
          local.context.insert(VenueRecord(
            id: value.id,
            name: value.name,
            city: nil,
            country: nil,
            latitude: nil,
            longitude: nil,
            ownerSupabaseId: value.ownerId.uuidString,
            lastModifiedAt: value.updatedAt,
            remoteUpdatedAt: value.updatedAt,
            needsRemoteSync: false))
        },
        update: { _, _ in XCTFail("An equal replay should be ignored") })
    }
    XCTAssertThrowsError(try merge())
    XCTAssertTrue(try local.loadAll().isEmpty)
    XCTAssertEqual(store.updatedAfter, BackendQuery.initialCollectionSyncFloor)
    XCTAssertEqual(snapshots, 0)
    reject = false
    try merge()
    try merge()
    XCTAssertEqual(try local.loadAll().map(\.id), [row.id])
    XCTAssertEqual(store.updatedAfter, self.start.addingTimeInterval(-BackendQuery.collectionSafetyOverlap))
    XCTAssertEqual(snapshots, 1)
  }

  func testFixture_whenItArrivesBeforeItsTeam_retriesOnlyTheMissingDependency() async throws {
    let schema = Schema([
      ScheduledMatchRecord.self,
      TeamRecord.self,
      PlayerRecord.self,
      TeamOfficialRecord.self,
      PendingCollectionDeletion.self,
    ])
    let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: schema, configurations: [configuration])
    let auth = WorkOSAuthController.previewSignedIn(userId: self.owner.uuidString)
    let local = SwiftDataScheduleStore(container: container, auth: auth)
    let team = UUID()
    var fixture = ScheduledMatch(homeTeam: "Local", awayTeam: "Visitors", kickoff: start)
    fixture.homeTeamId = team
    fixture.needsRemoteSync = true
    try local.save(fixture)
    var instant = self.start
    let queue = CollectionSyncQueue<ScheduledMatchRecord>(
      store: CollectionSyncStore(
        component: "schedule", context: local.context, find: local.record(id:), publish: local.publishSnapshot),
      auth: auth,
      notifications: NotificationCenter(),
      dateProvider: { instant },
      now: { instant })
    var attempts = 0
    var teamSaved = false
    queue.start(
      upload: { record, _ in
        XCTAssertEqual(record.homeTeamId, team)
        attempts += 1
        guard teamSaved else { throw BackendAPIError.forbidden(message: "forbidden_reference") }
        return instant
      },
      delete: { _ in XCTFail("Unexpected delete") },
      pull: { _, _ in })

    try await queue.refresh()
    XCTAssertEqual(attempts, 1)
    XCTAssertTrue(try XCTUnwrap(local.record(id: fixture.id)).needsRemoteSync)
    teamSaved = true
    instant = self.start.addingTimeInterval(5)
    try await queue.refresh(retryBlocked: false)
    XCTAssertEqual(attempts, 2)
    XCTAssertFalse(try XCTUnwrap(local.record(id: fixture.id)).needsRemoteSync)
    XCTAssertNil(CollectionSyncQueue<ScheduledMatchRecord>.retryDelay(
      after: BackendAPIError.forbidden(message: "account_disabled"), failures: 1))
    XCTAssertNil(Queue.retryDelay(after: BackendAPIError.forbidden(message: "forbidden_reference"), failures: 1))
  }

  func testLocalChange_whenSaveFails_doesNotLeakFailedEditIntoANewerReceipt() throws {
    let (_, local) = try makeStore()
    let venue = try local.create(name: "Committed", city: nil, country: nil)
    let savedID = venue.id
    let store = self.syncStore(local)
    XCTAssertThrowsError(try store.localChange {
      venue.name = "Did not save"
      throw CocoaError(.fileWriteOutOfSpace)
    })
    XCTAssertFalse(local.context.hasChanges)
    let readback = try XCTUnwrap(local.fetchVenue(id: savedID))
    try store.confirmUpload(readback, updatedAt: self.start, now: self.start)
    let committed = try ModelContext(local.context.container).fetch(FetchDescriptor<VenueRecord>())
    XCTAssertEqual(committed.map(\.name), ["Committed"])
    XCTAssertEqual(committed.first?.needsRemoteSync, false)
  }

  private func makeStore() throws -> (WorkOSAuthController, SwiftDataVenueLibraryStore) {
    let schema = Schema([VenueRecord.self, PendingCollectionDeletion.self])
    let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: schema, configurations: [configuration])
    let auth = WorkOSAuthController.previewSignedIn(userId: self.owner.uuidString)
    return (auth, SwiftDataVenueLibraryStore(container: container, auth: auth))
  }

  private func syncStore(_ local: SwiftDataVenueLibraryStore, persist: (() throws -> Void)? = nil) -> Store {
    Store(
      component: "venue_library",
      context: local.context,
      find: local.fetchVenue(id:),
      publish: local.notifyChanges,
      persist: persist)
  }
}
