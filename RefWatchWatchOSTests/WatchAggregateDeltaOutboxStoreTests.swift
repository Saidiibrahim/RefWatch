import XCTest
@testable import RefWatch_Watch_App
import RefWatchCore
import SwiftData

@MainActor
final class WatchAggregateDeltaOutboxStoreTests: XCTestCase {
  func testMarkAttemptedUpdatesFailureCountAndTimestamp() throws {
    let container = try WatchAggregateContainerFactory.makeContainer(inMemory: true)
    let store = WatchAggregateDeltaOutboxStore(container: container)
    let deltaId = UUID()
    let enqueuedAt = Date(timeIntervalSince1970: 1_000)
    let envelope = makeEnvelope(id: deltaId)

    try store.enqueue(envelope, enqueuedAt: enqueuedAt)

    let attemptDate = Date(timeIntervalSince1970: 2_000)
    try store.markAttempted(ids: [deltaId], at: attemptDate)

    let record = try XCTUnwrap(store.pendingDeltas().first)
    XCTAssertEqual(record.id, deltaId)
    XCTAssertEqual(record.failureCount, 1)
    XCTAssertEqual(record.lastAttemptAt, attemptDate)
    XCTAssertEqual(record.enqueuedAt, enqueuedAt)
  }

  func testPendingDeltasPersistAcrossStoreInitialization() throws {
    let schema = WatchAggregateModelSchema.schema
    let baseDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("watch-aggregate-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: baseDirectory) }

    let storeURL = baseDirectory.appendingPathComponent("outbox.sqlite")
    let configuration = ModelConfiguration(
      nil,
      schema: schema,
      url: storeURL,
      allowsSave: true,
      cloudKitDatabase: .none
    )
    let ownerID = UUID()

    do {
      let container = try ModelContainer(for: schema, configurations: [configuration])
      let store = WatchAggregateDeltaOutboxStore(container: container)
      var envelope = makeEnvelope()
      envelope.ownerID = ownerID
      try store.enqueue(envelope, enqueuedAt: Date(timeIntervalSince1970: 123))
    }

    let reloadContainer = try ModelContainer(for: schema, configurations: [configuration])
    let reloadedStore = WatchAggregateDeltaOutboxStore(container: reloadContainer)
    let pending = try reloadedStore.pendingDeltas()
    XCTAssertEqual(pending.count, 1)
    XCTAssertEqual(pending.first?.ownerID, ownerID)
  }

  func testEnqueue_whenOwnerChanges_doesNotRebindExistingDelta() throws {
    let container = try WatchAggregateContainerFactory.makeContainer(inMemory: true)
    let store = WatchAggregateDeltaOutboxStore(container: container)
    let id = UUID()
    let legacy = makeEnvelope(id: id)
    try store.enqueue(legacy)

    var claimed = legacy
    claimed.ownerID = UUID()
    XCTAssertThrowsError(try store.enqueue(claimed))
    XCTAssertNil(try store.pendingDeltas().first?.ownerID)
  }

  private func makeEnvelope(id: UUID = UUID()) -> AggregateDeltaEnvelope {
    AggregateDeltaEnvelope(
      id: id,
      entity: .team,
      action: .delete,
      payload: nil,
      modifiedAt: Date(),
      origin: .watch
    )
  }
}
