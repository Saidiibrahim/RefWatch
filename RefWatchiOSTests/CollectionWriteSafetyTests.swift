import Combine
import Foundation
import RefWatchCore
import SwiftData
import XCTest
@testable import RefWatchiOS

@MainActor
final class CollectionWriteSafetyTests: XCTestCase {
  private let owner = UUID()
  private let kickoff = Date(timeIntervalSince1970: 10000)
  private let firstReceipt = Date(timeIntervalSince1970: 20000)
  private let latestReceipt = Date(timeIntervalSince1970: 30000)

  func testUpload_whenEditedInFlight_keepsTheLatestStatusDirtyUntilItsOwnReceipt() async throws {
    let auth = CollectionWriteAuth(owner: owner)
    let store = try makeStore(auth: auth)
    let remote = ScheduleWriteRemote()
    let repository = self.makeRepository(store, auth, remote)
    defer {
      auth.signOut()
      remote.finishPendingRequests()
    }
    var match = self.makeMatch("Home")

    try repository.save(match)
    try await self.waitUntil("initial upload") { remote.pendingUploads[0] != nil }
    XCTAssertEqual(remote.uploads.first?.status, .scheduled)

    match.status = .inProgress
    match.notes = "Updated during the first upload"
    try repository.save(match)
    remote.acceptUpload(0, at: self.firstReceipt)
    try await self.waitUntil("upload of the newer edit") { remote.pendingUploads[1] != nil }

    let pending = try XCTUnwrap(store.record(id: match.id))
    XCTAssertEqual(pending.status, .inProgress)
    XCTAssertTrue(pending.needsRemoteSync)
    XCTAssertEqual(remote.uploads.map(\.id), [match.id, match.id])
    XCTAssertEqual(remote.uploads.map(\.status), [.scheduled, .inProgress])
    XCTAssertEqual(remote.uploads.last?.notes, match.notes)

    remote.acceptUpload(1, at: self.latestReceipt)
    try await self.waitUntil("durable receipt for the newer edit") {
      try store.record(id: match.id)?.needsRemoteSync == false
    }
    XCTAssertEqual(try store.record(id: match.id)?.remoteUpdatedAt, self.latestReceipt)
    XCTAssertEqual(try store.record(id: match.id)?.status, .inProgress)
  }

  func testRefresh_whenDeleteKeepsFailing_uploadsOtherChangesWithoutRevivingDeletedRow() async throws {
    let auth = CollectionWriteAuth(owner: owner)
    let store = try makeStore(auth: auth)
    let remote = ScheduleWriteRemote()
    let deleted = self.makeMatch("Removed")
    let dirty = self.makeMatch("Changed")
    let fetched = self.makeMatch("Fetched")
    try store.save(deleted)
    let repository = self.makeRepository(store, auth, remote)
    defer {
      auth.signOut()
      remote.finishPendingRequests()
    }
    try await self.waitUntil("initial pull") { remote.pullCount > 0 }

    try repository.delete(id: deleted.id)
    try await self.waitUntil("attempted deletion") { remote.pendingDeletions[0] != nil }
    remote.rows = [self.remoteRow(deleted), self.remoteRow(fetched)]
    try repository.save(dirty)
    var refreshFinished = false
    let refresh = Task { @MainActor in
      try? await repository.refreshFromRemote()
      refreshFinished = true
    }
    defer { refresh.cancel() }
    remote.rejectDeletion(0, with: .server(status: 503, message: "temporarily_unavailable"))

    try await self.waitUntil("upload for a different fixture") { remote.pendingUploads[0] != nil }
    XCTAssertEqual(remote.uploads.first?.id, dirty.id)
    remote.acceptUpload(0, at: self.firstReceipt)
    try await self.waitUntil("refresh completing and persisting a new row") {
      if !refreshFinished {
        return false
      }
      return try store.record(id: fetched.id) != nil
    }

    XCTAssertNil(try store.record(id: deleted.id))
    XCTAssertEqual(try self.pendingDeletions(in: store), [deleted.id])
    XCTAssertFalse(try XCTUnwrap(store.record(id: dirty.id)).needsRemoteSync)
    XCTAssertTrue(remote.deletions.allSatisfy { $0 == deleted.id })
  }

  func testDeletion_whenStoreReopens_clearsOnlyTheAcknowledgedTombstone() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appendingPathComponent("collection.store")
    let firstAuth = CollectionWriteAuth(owner: owner)
    let oldStore = try makeStore(auth: firstAuth, url: storeURL)
    let oldRemote = ScheduleWriteRemote()
    var original: BackendScheduleRepository? = self.makeRepository(oldStore, firstAuth, oldRemote)
    let previousSessionReleased = { [weak original] in original == nil }
    defer {
      firstAuth.signOut()
      oldRemote.finishPendingRequests()
    }
    let deleted = self.makeMatch("Removed")
    try oldStore.save(deleted)
    try XCTUnwrap(original).delete(id: deleted.id)
    try await self.waitUntil("deletion in the first session") { oldRemote.pendingDeletions[0] != nil }

    firstAuth.signOut()
    original = nil
    let auth = CollectionWriteAuth(owner: owner)
    let store = try makeStore(auth: auth, url: storeURL)
    let remote = ScheduleWriteRemote()
    XCTAssertFalse(store.context.container === oldStore.context.container)
    XCTAssertNil(try store.record(id: deleted.id))
    XCTAssertEqual(try self.pendingDeletions(in: store), [deleted.id])
    let reopened = self.makeRepository(store, auth, remote)
    defer {
      auth.signOut()
      remote.finishPendingRequests()
    }
    try await self.waitUntil("same deletion resumed after reopening") { remote.pendingDeletions[0] != nil }
    XCTAssertEqual(remote.deletions.first, deleted.id)
    let unrelated = self.makeMatch("Also removed")
    try store.save(unrelated)
    try reopened.delete(id: unrelated.id)

    let notFound = BackendAPIError.server(status: 404, message: "not_found")
    oldRemote.rejectDeletion(0, with: notFound)
    try await self.waitUntil("previous session releasing its repository", condition: previousSessionReleased)
    XCTAssertEqual(try self.pendingDeletions(in: store), [deleted.id, unrelated.id])

    remote.rejectDeletion(0, with: notFound)
    try await self.waitUntil("not_found converging after reopening") {
      try self.pendingDeletions(in: store) == [unrelated.id]
    }
    XCTAssertNil(try store.record(id: deleted.id))
    XCTAssertEqual(remote.deletions.filter { $0 == deleted.id }, [deleted.id])
  }

  func testDeletion_whenFixtureIsRecreatedInFlight_uploadsTheReplacement() async throws {
    let auth = CollectionWriteAuth(owner: owner)
    let store = try makeStore(auth: auth)
    let remote = ScheduleWriteRemote()
    var match = self.makeMatch("Home")
    try store.save(match)
    let repository = self.makeRepository(store, auth, remote)
    defer {
      auth.signOut()
      remote.finishPendingRequests()
    }
    try repository.delete(id: match.id)
    try await self.waitUntil("in-flight deletion") { remote.pendingDeletions[0] != nil }
    XCTAssertEqual(try self.pendingDeletions(in: store), [match.id])

    match.status = .inProgress
    match.notes = "Restored after deletion started"
    try repository.save(match)
    XCTAssertTrue(try self.pendingDeletions(in: store).isEmpty)
    remote.acceptDeletion(0)
    try await self.waitUntil("upload of the replacement") { remote.pendingUploads[0] != nil }
    XCTAssertEqual(remote.uploads.first?.id, match.id)
    XCTAssertEqual(remote.uploads.first?.notes, match.notes)
    XCTAssertTrue(try XCTUnwrap(store.record(id: match.id)).needsRemoteSync)

    remote.acceptUpload(0, at: self.latestReceipt)
    try await self.waitUntil("receipt for the replacement") {
      try store.record(id: match.id)?.needsRemoteSync == false
    }
    XCTAssertEqual(try store.record(id: match.id)?.status, .inProgress)
    XCTAssertTrue(try self.pendingDeletions(in: store).isEmpty)
  }

  func testUpload_whenOwnerSignsOutAndReopens_ignoresThePreviousSessionsSuccess() async throws {
    let firstAuth = CollectionWriteAuth(owner: owner)
    let oldStore = try makeStore(auth: firstAuth)
    let oldRemote = ScheduleWriteRemote()
    var original: BackendScheduleRepository? = self.makeRepository(oldStore, firstAuth, oldRemote)
    let previousSessionReleased = { [weak original] in original == nil }
    defer {
      firstAuth.signOut()
      oldRemote.finishPendingRequests()
    }
    var match = self.makeMatch("Home")
    try XCTUnwrap(original).save(match)
    try await self.waitUntil("upload in the first session") { oldRemote.pendingUploads[0] != nil }

    firstAuth.signOut()
    original = nil
    let auth = CollectionWriteAuth(owner: owner)
    let container = oldStore.context.container
    let store = try makeStore(auth: auth, container: container)
    let remote = ScheduleWriteRemote()
    let reopened = self.makeRepository(store, auth, remote)
    defer {
      auth.signOut()
      remote.finishPendingRequests()
    }
    try await self.waitUntil("replay of the dirty fixture after reopening") { remote.pendingUploads[0] != nil }
    match.status = .completed
    try reopened.save(match)

    oldRemote.acceptUpload(0, at: self.firstReceipt)
    try await self.waitUntil("previous session releasing its repository", condition: previousSessionReleased)
    let readback = try makeStore(auth: auth, container: container)
    let retained = try XCTUnwrap(readback.record(id: match.id))
    XCTAssertTrue(retained.needsRemoteSync)
    XCTAssertEqual(retained.status, .completed)
    XCTAssertNil(retained.remoteUpdatedAt)

    remote.acceptUpload(0, at: self.firstReceipt)
    try await self.waitUntil("new session uploading its newer edit") { remote.pendingUploads[1] != nil }
    XCTAssertEqual(remote.uploads.last?.status, .completed)
    remote.acceptUpload(1, at: self.latestReceipt)
    try await self.waitUntil("receipt from the new session") {
      try store.record(id: match.id)?.remoteUpdatedAt == self.latestReceipt
    }
    XCTAssertFalse(try XCTUnwrap(store.record(id: match.id)).needsRemoteSync)
  }

  func testPull_whenResponseContainsAnotherOwnersRows_keepsThemOutOfTheStore() async throws {
    let auth = CollectionWriteAuth(owner: owner)
    let store = try makeStore(auth: auth)
    let remote = ScheduleWriteRemote()
    let existing = self.makeMatch("Keep this fixture")
    let foreign = self.makeMatch("Foreign fixture")
    let foreignOwner = UUID()
    try store.save(existing)
    let repository = self.makeRepository(store, auth, remote)
    defer {
      auth.signOut()
      remote.finishPendingRequests()
    }
    try await self.waitUntil("initial empty pull") { remote.pullCount > 0 }
    remote.rows = [
      self.remoteRow(foreign, owner: foreignOwner),
      self.remoteRow(existing, owner: foreignOwner, deleted: true),
    ]

    var refreshFinished = false
    let refresh = Task { @MainActor in
      try? await repository.refreshFromRemote()
      refreshFinished = true
    }
    defer { refresh.cancel() }
    try await self.waitUntil("pull containing foreign-owner rows") { refreshFinished && remote.pullCount > 1 }
    XCTAssertNil(try store.record(id: foreign.id))
    XCTAssertEqual(try store.record(id: existing.id)?.homeName, existing.homeTeam)
    XCTAssertEqual(try store.record(id: existing.id)?.ownerSupabaseId, self.owner.uuidString)
  }

  func testVenueUpload_whenOneRequestFails_savesTheNextVenueWhileTheFirstWaits() async throws {
    let auth = CollectionWriteAuth(owner: owner)
    let schema = Schema([VenueRecord.self, PendingCollectionDeletion.self])
    let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: schema, configurations: [config])
    let store = SwiftDataVenueLibraryStore(container: container, auth: auth)
    let remote = VenueWriteRemote()
    let repository = BackendVenueLibraryRepository(
      store: store, authStateProvider: auth, api: remote, diagnosticsNotifications: NotificationCenter())
    defer {
      auth.signOut()
      remote.cancelPendingUploads()
    }
    let failing = try repository.create(name: "Temporarily offline", city: nil, country: nil)
    try await self.waitUntil("first venue upload") { !remote.pending.isEmpty }
    let sibling = try repository.create(name: "Another venue", city: nil, country: nil)
    remote.rejectLatestUpload()
    try await self.waitUntil("unrelated venue receipt") { !sibling.needsRemoteSync }

    XCTAssertEqual(Array(remote.attemptedIDs.prefix(2)), [failing.id, sibling.id])
    XCTAssertTrue(failing.needsRemoteSync)
  }

  private func makeStore(
    auth: CollectionWriteAuth,
    container: ModelContainer? = nil,
    url: URL? = nil) throws -> SwiftDataScheduleStore
  {
    if let container {
      return SwiftDataScheduleStore(container: container, auth: auth)
    }
    let schema = Schema([
      ScheduledMatchRecord.self, TeamRecord.self, PlayerRecord.self, TeamOfficialRecord.self,
      PendingCollectionDeletion.self,
    ])
    let configuration = url.map { ModelConfiguration(schema: schema, url: $0, cloudKitDatabase: .none) }
      ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    return try SwiftDataScheduleStore(
      container: ModelContainer(for: schema, configurations: [configuration]), auth: auth)
  }

  private func pendingDeletions(in store: SwiftDataScheduleStore) throws -> Set<UUID> {
    let context = ModelContext(store.context.container)
    let deletions = try context.fetch(FetchDescriptor<PendingCollectionDeletion>())
    return Set(deletions.filter { $0.collection == "schedule" }.map(\.rowID))
  }

  private func makeRepository(
    _ store: SwiftDataScheduleStore,
    _ auth: CollectionWriteAuth,
    _ remote: ScheduleWriteRemote) -> BackendScheduleRepository
  {
    BackendScheduleRepository(
      store: store,
      authStateProvider: auth,
      api: remote,
      diagnosticsNotifications: NotificationCenter(),
      pullInterval: 3600)
  }

  private func makeMatch(_ homeName: String) -> ScheduledMatch {
    ScheduledMatch(homeTeam: homeName, awayTeam: "Away", kickoff: self.kickoff, ownerSupabaseId: self.owner.uuidString)
  }

  private func remoteRow(
    _ match: ScheduledMatch,
    owner: UUID? = nil,
    deleted: Bool = false) -> ScheduleRemoteContract.RemoteScheduledMatch
  {
    .init(
      id: match.id,
      ownerId: owner ?? self.owner,
      homeTeamName: match.homeTeam,
      awayTeamName: match.awayTeam,
      kickoffAt: match.kickoff,
      status: match.status,
      competitionId: nil,
      competitionName: nil,
      venueId: nil,
      venueName: nil,
      homeTeamId: nil,
      awayTeamId: nil,
      homeMatchSheet: nil,
      awayMatchSheet: nil,
      notes: nil,
      sourceDeviceId: nil,
      createdAt: self.kickoff,
      updatedAt: self.latestReceipt,
      deletedAt: deleted ? self.latestReceipt : nil)
  }

  private func waitUntil(
    _ description: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    condition: () throws -> Bool) async throws
  {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(3))
    while clock.now < deadline {
      if try condition() {
        return
      }
      try await clock.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for \(description)", file: file, line: line)
    throw URLError(.timedOut)
  }
}

@MainActor
private final class CollectionWriteAuth: @MainActor AuthStateProviding {
  private var owner: UUID?
  private let changes = PassthroughSubject<AuthState, Never>()

  init(owner: UUID) {
    self.owner = owner
  }

  var state: AuthState {
    self.owner.map { .signedIn(userId: $0.uuidString, email: nil, displayName: nil) } ?? .signedOut
  }

  var currentUserId: String? {
    self.owner?.uuidString
  }

  var currentEmail: String? {
    nil
  }

  var currentDisplayName: String? {
    nil
  }

  var statePublisher: AnyPublisher<AuthState, Never> {
    self.changes.eraseToAnyPublisher()
  }

  func signOut() {
    self.owner = nil
    self.changes.send(.signedOut)
  }
}

@MainActor
private final class ScheduleWriteRemote: ScheduleRemoteServing {
  private(set) var uploads: [ScheduleRemoteContract.UpsertRequest] = []
  private(set) var deletions: [UUID] = []
  private(set) var pendingUploads: [Int: CheckedContinuation<ScheduleRemoteContract.SyncResult, any Error>] = [:]
  private(set) var pendingDeletions: [Int: CheckedContinuation<Void, any Error>] = [:]
  private(set) var pullCount = 0
  var rows: [ScheduleRemoteContract.RemoteScheduledMatch] = []
  private var stopped = false

  func fetchScheduledMatches(
    ownerId _: UUID, updatedAfter _: Date?) async throws -> [ScheduleRemoteContract.RemoteScheduledMatch]
  {
    guard !self.stopped else { throw CancellationError() }
    self.pullCount += 1
    return self.rows
  }

  func syncScheduledMatch(
    _ request: ScheduleRemoteContract.UpsertRequest) async throws -> ScheduleRemoteContract.SyncResult
  {
    guard !self.stopped else { throw CancellationError() }
    let index = self.uploads.count
    self.uploads.append(request)
    return try await withCheckedThrowingContinuation { self.pendingUploads[index] = $0 }
  }

  func deleteScheduledMatch(id: UUID) async throws {
    guard !self.stopped else { throw CancellationError() }
    let index = self.deletions.count
    self.deletions.append(id)
    try await withCheckedThrowingContinuation { self.pendingDeletions[index] = $0 }
  }

  func acceptUpload(_ index: Int, at receipt: Date) {
    self.pendingUploads.removeValue(forKey: index)?.resume(returning: .init(updatedAt: receipt))
  }

  func rejectDeletion(_ index: Int, with error: BackendAPIError) {
    self.pendingDeletions.removeValue(forKey: index)?.resume(throwing: error)
  }

  func acceptDeletion(_ index: Int) {
    self.pendingDeletions.removeValue(forKey: index)?.resume()
  }

  func finishPendingRequests() {
    self.stopped = true
    let uploads = self.pendingUploads.values
    let deletions = self.pendingDeletions.values
    self.pendingUploads.removeAll()
    self.pendingDeletions.removeAll()
    for upload in uploads {
      upload.resume(throwing: CancellationError())
    }
    for deletion in deletions {
      deletion.resume(throwing: CancellationError())
    }
  }
}

@MainActor
private final class VenueWriteRemote: VenueRemoteServing {
  private(set) var attemptedIDs: [UUID] = []
  private(set) var pending: [CheckedContinuation<VenueRemoteContract.SyncResult, any Error>] = []
  private var failingID: UUID?
  private var stopped = false

  func fetchVenues(ownerId _: UUID, updatedAfter _: Date?) async throws -> [VenueRemoteContract.RemoteVenue] {
    []
  }

  func syncVenue(_ request: VenueRemoteContract.VenueRequest) async throws -> VenueRemoteContract.SyncResult {
    guard !self.stopped else { throw CancellationError() }
    self.attemptedIDs.append(request.id)
    if self.failingID == nil {
      self.failingID = request.id
    }
    if self.failingID == request.id {
      return try await withCheckedThrowingContinuation { self.pending.append($0) }
    }
    return .init(updatedAt: Date(timeIntervalSince1970: 20000))
  }

  func deleteVenue(venueId _: UUID) async throws {}

  func rejectLatestUpload() {
    self.pending.popLast()?.resume(throwing: BackendAPIError.server(status: 503, message: "temporarily_unavailable"))
  }

  func cancelPendingUploads() {
    self.stopped = true
    let continuing = self.pending
    self.pending.removeAll()
    for request in continuing {
      request.resume(throwing: CancellationError())
    }
  }
}
