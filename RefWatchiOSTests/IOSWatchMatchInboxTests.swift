import Combine
import Foundation
import RefWatchCore
import WatchConnectivity
import XCTest
@testable import RefWatchiOS

@MainActor
final class IOSWatchMatchInboxTests: XCTestCase {
  func testWatchRefresh_whenNoWatchAppIsAvailable_drainsInboxWithoutAnError() async throws {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let auth = WatchTransferAuth()
    let ownerID = UUID()
    auth.ownerID = ownerID
    let snapshot = CompletedMatch(match: Match(), events: [], ownerId: ownerID.uuidString)
    let key = try XCTUnwrap(WatchMatchDelivery.Key(snapshot: snapshot))
    let inbox = IOSWatchMatchInbox(directory: directory)
    try inbox.stage(WatchMatchDelivery.encode(snapshot), key: key)
    let history = WatchTransferHistory()
    let context = WatchTransferContext()
    let diagnostics = NotificationCenter()
    var errors: [Notification] = []
    let observer = diagnostics.publisher(for: .syncNonrecoverableError).sink { errors.append($0) }
    defer { observer.cancel() }
    let client = IOSConnectivitySyncClient(
      history: history,
      auth: auth,
      watchMatchInbox: inbox,
      diagnosticsNotifications: diagnostics,
      watchContextOverride: { context.session })

    client.handleAuthState(auth.state)
    client.refreshWatchSession(forceOwnerPublication: true)
    await self.drainDiagnostics()

    XCTAssertEqual(history.saved.map(\.id), [snapshot.id])
    XCTAssertTrue(inbox.isSaved(key))
    XCTAssertEqual(context.updateAttempts, 0)
    XCTAssertTrue(errors.isEmpty)
  }

  func testWatchRefresh_whenWatchInstalls_republishesCurrentOwnerAndStripsPreviousSnapshots() {
    let auth = WatchTransferAuth()
    let firstOwner = UUID()
    let secondOwner = UUID()
    let snapshot = Data("snapshot".utf8)
    auth.ownerID = firstOwner
    let context = WatchTransferContext()
    context.applicationContext = [
      WatchMatchDelivery.ownerContextKey: firstOwner.uuidString,
      WatchMatchDelivery.scopedAggregateSnapshot: snapshot,
    ]
    let client = IOSConnectivitySyncClient(
      history: WatchTransferHistory(), auth: auth, watchContextOverride: { context.session })

    client.handleAuthState(auth.state)
    XCTAssertEqual(context.updateAttempts, 0)
    context.canDeliver = true
    client.refreshWatchSession(forceOwnerPublication: true)
    XCTAssertEqual(context.updateAttempts, 1)
    XCTAssertEqual(context.applicationContext[WatchMatchDelivery.ownerContextKey] as? String, firstOwner.uuidString)
    XCTAssertEqual(context.applicationContext[WatchMatchDelivery.scopedAggregateSnapshot] as? Data, snapshot)

    auth.ownerID = secondOwner
    client.handleAuthState(auth.state)
    XCTAssertEqual(context.updateAttempts, 2)
    XCTAssertEqual(context.applicationContext[WatchMatchDelivery.ownerContextKey] as? String, secondOwner.uuidString)
    XCTAssertNil(context.applicationContext[WatchMatchDelivery.scopedAggregateSnapshot])

    context.applicationContext[WatchMatchDelivery.scopedAggregateSnapshot] = snapshot
    context.canDeliver = false
    auth.ownerID = nil
    client.handleAuthState(auth.state)
    XCTAssertEqual(context.updateAttempts, 3)
    XCTAssertEqual(context.applicationContext[WatchMatchDelivery.ownerContextKey] as? String, "")
    XCTAssertNil(context.applicationContext[WatchMatchDelivery.scopedAggregateSnapshot])
  }

  func testWatchRefresh_whenTransportAndInboxFail_reportsOnlyActionableErrorsAndRetriesPublication() async throws {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let auth = WatchTransferAuth()
    let ownerID = UUID()
    auth.ownerID = ownerID
    let history = WatchTransferHistory()
    history.shouldFail = true
    let inbox = IOSWatchMatchInbox(directory: directory)
    let snapshot = CompletedMatch(match: Match(), events: [], ownerId: ownerID.uuidString)
    let key = try XCTUnwrap(WatchMatchDelivery.Key(snapshot: snapshot))
    let context = WatchTransferContext()
    context.canDeliver = true
    context.applicationContext[WatchMatchDelivery.ownerContextKey] = ownerID.uuidString
    let diagnostics = NotificationCenter()
    var contexts: [String] = []
    var messages: [String] = []
    let observer = diagnostics.publisher(for: .syncNonrecoverableError).sink { notification in
      contexts.append(notification.userInfo?["context"] as? String ?? "")
      messages.append(notification.userInfo?["error"] as? String ?? "")
    }
    defer { observer.cancel() }
    let client = IOSConnectivitySyncClient(
      history: history,
      auth: auth,
      watchMatchInbox: inbox,
      diagnosticsNotifications: diagnostics,
      watchContextOverride: { context.session })

    context.error = NSError(domain: WCErrorDomain, code: WCError.Code.deviceNotPaired.rawValue)
    client.handleAuthState(auth.state)
    client.refreshWatchSession(forceOwnerPublication: true)
    context.error = NSError(domain: WCErrorDomain, code: WCError.Code.watchAppNotInstalled.rawValue)
    client.refreshWatchSession(forceOwnerPublication: true)
    XCTAssertEqual(context.updateAttempts, 2)

    try inbox.stage(WatchMatchDelivery.encode(snapshot), key: key)
    context.error = NSError(
      domain: WCErrorDomain,
      code: WCError.Code.invalidParameter.rawValue,
      userInfo: [NSLocalizedDescriptionKey: ownerID.uuidString])
    client.refreshWatchSession(forceOwnerPublication: true)
    await self.drainDiagnostics()
    XCTAssertEqual(contexts, ["ios.watchMatch.ownerContext", "ios.watchMatch.save"])
    XCTAssertFalse(messages.joined().contains(ownerID.uuidString))
    XCTAssertEqual(try inbox.pending(for: ownerID), [key])

    context.error = nil
    history.shouldFail = false
    client.refreshWatchSession()
    XCTAssertEqual(context.updateAttempts, 4)
    XCTAssertEqual(context.applicationContext[WatchMatchDelivery.ownerContextKey] as? String, ownerID.uuidString)
    XCTAssertTrue(inbox.isSaved(key))
  }

  func testWatchMatch_whenLocalSaveFails_remainsPendingAndAcknowledgesAfterRelaunch() throws {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let auth = WatchTransferAuth()
    let ownerID = UUID()
    let snapshot = CompletedMatch(match: Match(), events: [], ownerId: ownerID.uuidString)
    let key = try XCTUnwrap(WatchMatchDelivery.Key(snapshot: snapshot))
    let initialInbox = IOSWatchMatchInbox(directory: directory)
    try initialInbox.stage(WatchMatchDelivery.encode(snapshot), key: key)

    var receipts: [WatchMatchDelivery.Key] = []
    let history = WatchTransferHistory()
    history.shouldFail = true
    auth.ownerID = ownerID
    let initialClient = IOSConnectivitySyncClient(
      history: history, auth: auth, watchMatchInbox: initialInbox, receiptHandler: { receipts.append($0) })
    initialClient.handleAuthState(auth.state)
    XCTAssertEqual(history.saveAttempts, 1)
    XCTAssertTrue(receipts.isEmpty)
    XCTAssertEqual(try initialInbox.pending(for: ownerID), [key])

    history.shouldFail = false
    let reopenedInbox = IOSWatchMatchInbox(directory: directory)
    let relaunched = IOSConnectivitySyncClient(
      history: history, auth: auth, watchMatchInbox: reopenedInbox, receiptHandler: { receipts.append($0) })
    relaunched.handleAuthState(auth.state)
    XCTAssertEqual(history.saved.map(\.id), [snapshot.id])
    XCTAssertEqual(receipts, [key])
    XCTAssertTrue(try reopenedInbox.pending(for: ownerID).isEmpty)

    // A lost acknowledgment may be retried after the user deletes the local result.
    try history.delete(id: snapshot.id)
    try reopenedInbox.stage(WatchMatchDelivery.encode(snapshot), key: key)
    relaunched.saveWatchMatch(key)
    XCTAssertTrue(history.saved.isEmpty)
    XCTAssertEqual(history.saveAttempts, 2)
    XCTAssertEqual(receipts, [key, key])
  }

  func testWatchMatch_whenSignedOutOrDifferentAccount_neverAttachesOrAcknowledgesAnotherOwner() throws {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let inbox = IOSWatchMatchInbox(directory: directory)
    let ownerID = UUID()
    let snapshot = CompletedMatch(match: Match(), events: [], ownerId: ownerID.uuidString)
    let key = try XCTUnwrap(WatchMatchDelivery.Key(snapshot: snapshot))
    try inbox.stage(WatchMatchDelivery.encode(snapshot), key: key)
    let auth = WatchTransferAuth()
    let history = WatchTransferHistory()
    var receipts: [WatchMatchDelivery.Key] = []
    let client = IOSConnectivitySyncClient(
      history: history, auth: auth, watchMatchInbox: inbox, receiptHandler: { receipts.append($0) })

    client.handleAuthState(.signedOut)
    client.saveWatchMatch(key)
    auth.ownerID = UUID()
    client.handleAuthState(auth.state)
    client.saveWatchMatch(key)
    XCTAssertEqual(try inbox.pending(for: ownerID), [key])
    XCTAssertEqual(history.saveAttempts, 0)
    XCTAssertTrue(receipts.isEmpty)

    auth.ownerID = ownerID
    client.handleAuthState(auth.state)
    XCTAssertEqual(history.saved.first?.ownerId, ownerID.uuidString)
    XCTAssertEqual(receipts, [key])
  }

  func testWatchMatch_whenMetadataAndPayloadDisagree_staysOutOfHistory() throws {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let inbox = IOSWatchMatchInbox(directory: directory)
    let ownerID = UUID()
    let snapshot = CompletedMatch(match: Match(), events: [], ownerId: UUID().uuidString)
    let key = WatchMatchDelivery.Key(ownerID: ownerID, matchID: snapshot.id)
    try inbox.stage(WatchMatchDelivery.encode(snapshot), key: key)
    try inbox.quarantineLegacy(Data("legacy".utf8), id: UUID())
    let auth = WatchTransferAuth()
    auth.ownerID = ownerID
    let history = WatchTransferHistory()
    var receipts: [WatchMatchDelivery.Key] = []
    let client = IOSConnectivitySyncClient(
      history: history, auth: auth, watchMatchInbox: inbox, receiptHandler: { receipts.append($0) })
    client.handleAuthState(auth.state)
    XCTAssertEqual(history.saveAttempts, 0)
    XCTAssertTrue(receipts.isEmpty)
    XCTAssertEqual(try inbox.pending(for: ownerID), [key])
  }

  func testWatchMatch_whenSavePreviouslySucceededWithoutReceipt_preservesLaterEdit() throws {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let ownerID = UUID()
    let auth = WatchTransferAuth()
    auth.ownerID = ownerID
    let history = WatchTransferHistory()
    let initial = CompletedMatch(match: Match(), events: [], ownerId: ownerID.uuidString)
    var edited = initial
    edited.match.homeScore = 2
    try history.save(edited)

    let inbox = IOSWatchMatchInbox(directory: directory)
    let key = try XCTUnwrap(WatchMatchDelivery.Key(snapshot: initial))
    try inbox.stage(WatchMatchDelivery.encode(initial), key: key)
    var receipts: [WatchMatchDelivery.Key] = []
    let client = IOSConnectivitySyncClient(
      history: history, auth: auth, watchMatchInbox: inbox, receiptHandler: { receipts.append($0) })
    client.handleAuthState(auth.state)
    XCTAssertEqual(history.saved.first?.match.homeScore, 2)
    XCTAssertEqual(history.saveAttempts, 1)
    XCTAssertEqual(receipts, [key])
  }

  func testWatchMatch_whenFixtureSaveFails_retriesUsingTheDurableResultBeforeReceipt() throws {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let ownerID = UUID()
    let fixture = ScheduledMatch(
      homeTeam: "Home", awayTeam: "Away", kickoff: Date(), status: .inProgress, ownerSupabaseId: ownerID.uuidString)
    let schedule = WatchTransferSchedule(fixture)
    schedule.shouldFail = true
    let auth = WatchTransferAuth()
    auth.ownerID = ownerID
    let history = WatchTransferHistory()
    let result = CompletedMatch(
      match: Match(scheduledMatchId: fixture.id), events: [], ownerId: ownerID.uuidString)
    let key = try XCTUnwrap(WatchMatchDelivery.Key(snapshot: result))
    let inbox = IOSWatchMatchInbox(directory: directory)
    try inbox.stage(WatchMatchDelivery.encode(result), key: key)
    var receipts: [WatchMatchDelivery.Key] = []
    let client = IOSConnectivitySyncClient(
      history: history,
      auth: auth,
      scheduleStore: schedule,
      watchMatchInbox: inbox,
      receiptHandler: { receipts.append($0) })
    client.handleAuthState(auth.state)

    XCTAssertEqual(history.saved.map(\.id), [result.id])
    XCTAssertFalse(inbox.isSaved(key))
    XCTAssertTrue(receipts.isEmpty)
    schedule.shouldFail = false
    client.saveWatchMatch(key)
    XCTAssertEqual(schedule.loadAll().first?.status, .completed)
    XCTAssertEqual(history.saveAttempts, 1)
    XCTAssertTrue(inbox.isSaved(key))
    XCTAssertEqual(receipts, [key])
  }

  func testAggregateDeltas_whenAnOwnedWriteFails_retainsTheQueueAndRejectsOtherOwners() async {
    let directory = self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let ownerID = UUID()
    let auth = WatchTransferAuth()
    auth.ownerID = ownerID
    let client = IOSConnectivitySyncClient(
      history: WatchTransferHistory(),
      auth: auth,
      watchMatchInbox: IOSWatchMatchInbox(directory: directory),
      aggregateRetryDelay: .milliseconds(25))
    let first = self.aggregateDelta(ownerID: ownerID)
    let second = self.aggregateDelta(ownerID: ownerID)
    let processed = self.expectation(description: "Both owned deltas processed in order")
    let handler = WatchTransferDeltaHandler(failOnce: first.id) { envelope in
      if envelope.id == second.id {
        processed.fulfill()
      }
    }
    client.handleAuthState(auth.state)
    client.setAggregateDeltaHandler(handler)

    client.enqueueAggregateDelta(self.aggregateDelta(ownerID: nil))
    client.enqueueAggregateDelta(self.aggregateDelta(ownerID: UUID()))
    client.enqueueAggregateDelta(first)
    client.enqueueAggregateDelta(second)
    client.enqueueAggregateDelta(second)
    await fulfillment(of: [processed], timeout: 2)
    XCTAssertEqual(handler.attempts, [first.id, first.id, second.id])
    if handler.attemptTimes.count >= 2 {
      XCTAssertGreaterThanOrEqual(handler.attemptTimes[0].duration(to: handler.attemptTimes[1]), .milliseconds(25))
    }
  }

  private func aggregateDelta(ownerID: UUID?) -> AggregateDeltaEnvelope {
    AggregateDeltaEnvelope(
      id: UUID(), entity: .team, action: .delete, payload: nil, modifiedAt: Date(), origin: .watch, ownerID: ownerID)
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  private func drainDiagnostics() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}

@MainActor
private final class WatchTransferContext {
  var canDeliver = false
  var applicationContext: [String: Any] = [:]
  var error: Error?
  private(set) var updateAttempts = 0

  var session: IOSConnectivitySyncClient.WatchContextSession {
    IOSConnectivitySyncClient.WatchContextSession(
      canDeliver: self.canDeliver,
      applicationContext: self.applicationContext,
      updateApplicationContext: { context in
        self.updateAttempts += 1
        if let error = self.error {
          throw error
        }
        self.applicationContext = context
      })
  }
}

@MainActor
private final class WatchTransferAuth: @MainActor AuthenticationProviding {
  var ownerID: UUID?
  var state: AuthState {
    self.currentUserId.map { .signedIn(userId: $0, email: nil, displayName: nil) } ?? .signedOut
  }

  var currentUserId: String? {
    self.ownerID?.uuidString
  }

  var currentEmail: String? {
    nil
  }

  var currentDisplayName: String? {
    nil
  }
}

@MainActor
private final class WatchTransferHistory: WatchMatchHistoryStoring {
  private(set) var saved: [CompletedMatch] = []
  private(set) var saveAttempts = 0
  var shouldFail = false
  private var deletedIDs: Set<UUID> = []

  func loadAll() throws -> [CompletedMatch] {
    self.saved
  }

  func save(_ match: CompletedMatch) throws {
    self.saveAttempts += 1
    if self.shouldFail {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    self.saved.append(match)
  }

  func saveWatchResultIfAbsent(_ match: CompletedMatch) throws -> CompletedMatch? {
    guard !self.deletedIDs.contains(match.id) else { return nil }
    if let existing = self.saved.first(where: { $0.id == match.id }) {
      return existing
    }
    try self.save(match)
    return match
  }

  func delete(id: UUID) throws {
    self.deletedIDs.insert(id)
    self.saved.removeAll { $0.id == id }
  }

  func wipeAll() throws {
    self.saved.removeAll()
  }
}

@MainActor
private final class WatchTransferSchedule: ScheduleStoring {
  let store: InMemoryScheduleStore
  var shouldFail = false

  init(_ initial: ScheduledMatch) {
    self.store = InMemoryScheduleStore(initial: [initial])
  }

  var changesPublisher: AnyPublisher<[ScheduledMatch], Never> {
    self.store.changesPublisher
  }

  func loadAll() -> [ScheduledMatch] {
    self.store.loadAll()
  }

  func save(_ item: ScheduledMatch) throws {
    if self.shouldFail {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    try self.store.save(item)
  }

  func delete(id: UUID) throws {
    try self.store.delete(id: id)
  }

  func wipeAll() throws {
    try self.store.wipeAll()
  }

  func refreshFromRemote() async throws {}
}

@MainActor
private final class WatchTransferDeltaHandler: AggregateDeltaHandling {
  let failOnce: UUID
  let onApplied: (AggregateDeltaEnvelope) -> Void
  private(set) var attempts: [UUID] = []
  private(set) var attemptTimes: [ContinuousClock.Instant] = []

  init(failOnce: UUID, onApplied: @escaping (AggregateDeltaEnvelope) -> Void) {
    self.failOnce = failOnce
    self.onApplied = onApplied
  }

  func processDelta(_ envelope: AggregateDeltaEnvelope) async throws {
    let firstAttempt = !self.attempts.contains(envelope.id)
    self.attempts.append(envelope.id)
    self.attemptTimes.append(ContinuousClock.now)
    if firstAttempt, envelope.id == self.failOnce {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    self.onApplied(envelope)
  }
}
