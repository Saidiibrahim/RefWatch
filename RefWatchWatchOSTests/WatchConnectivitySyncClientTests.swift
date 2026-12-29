import Foundation
import RefWatchCore
import Testing
import WatchConnectivity
@testable import RefWatch_Watch_App

private final class MockWCSession: WCSessioning {
  var isReachable = false
  var canTransferFiles = false
  var outstandingCompletedMatches: Set<WatchMatchDelivery.Key> = []
  var delegate: WCSessionDelegate?
  var receivedApplicationContext: [String: Any] = [:]
  private(set) var fileTransfers: [(URL, WatchMatchDelivery.Key)] = []

  func activate() {}
  func sendMessage(_ message: [String: Any], errorHandler: @escaping (Error) -> Void) {}
  func transferUserInfo(_ userInfo: [String: Any]) {}

  func transferCompletedMatch(_ url: URL, key: WatchMatchDelivery.Key) {
    self.fileTransfers.append((url, key))
    self.outstandingCompletedMatches.insert(key)
  }
}

@MainActor
struct WatchConnectivitySyncClientTests {
  @Test
  func flushCompletedMatches_whenRelaunchedRetriesUntilTheExactSaveReceipt() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let ownerID = UUID()
    let firstSession = MockWCSession()
    firstSession.receivedApplicationContext = [WatchMatchDelivery.ownerContextKey: ownerID.uuidString]
    let initialClient = WatchConnectivitySyncClient(
      session: firstSession,
      completedMatches: WatchMatchOutbox(directory: directory))
    let result = CompletedMatch(match: Match(), events: [], ownerId: ownerID.uuidString)
    let key = try #require(WatchMatchDelivery.Key(snapshot: result))

    try initialClient.sendCompletedMatch(result)
    var replay = result
    replay.match.homeScore += 1
    try initialClient.sendCompletedMatch(replay)
    #expect(firstSession.fileTransfers.isEmpty)

    let relaunchedSession = MockWCSession()
    relaunchedSession.canTransferFiles = true
    relaunchedSession.receivedApplicationContext = firstSession.receivedApplicationContext
    let relaunched = WatchConnectivitySyncClient(
      session: relaunchedSession,
      completedMatches: WatchMatchOutbox(directory: directory))
    #expect(relaunchedSession.fileTransfers.map(\.1) == [key])
    let firstFile = try #require(relaunchedSession.fileTransfers.first?.0)
    let loaded = try WatchMatchDelivery.decode(Data(contentsOf: firstFile))
    #expect(loaded.id == result.id)
    #expect(loaded.ownerId == result.ownerId)
    #expect(loaded.match.homeScore == result.match.homeScore)
    relaunched.flushCompletedMatches()
    #expect(relaunchedSession.fileTransfers.count == 1)

    // The system delivery finished, but the phone's application receipt was lost.
    relaunchedSession.outstandingCompletedMatches.remove(key)
    relaunched.acknowledgeCompletedMatch(.init(ownerID: UUID(), matchID: key.matchID))
    relaunched.flushCompletedMatches()
    #expect(relaunchedSession.fileTransfers.map(\.1) == [key, key])

    relaunched.acknowledgeCompletedMatch(key)
    relaunched.acknowledgeCompletedMatch(key)
    relaunchedSession.outstandingCompletedMatches.remove(key)
    relaunched.flushCompletedMatches()
    #expect(relaunchedSession.fileTransfers.count == 2)
    #expect(!FileManager.default.fileExists(atPath: firstFile.path))
  }

  @Test
  func sendCompletedMatch_whenAccountChanges_keepsTheOriginalOwnersFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let owner = UUID()
    let other = UUID()
    let session = MockWCSession()
    session.canTransferFiles = true
    session.receivedApplicationContext = [WatchMatchDelivery.ownerContextKey: other.uuidString]
    let store = WatchMatchOutbox(directory: directory)
    let client = WatchConnectivitySyncClient(session: session, completedMatches: store)

    try client.sendCompletedMatch(CompletedMatch(match: Match(), events: []))
    try client.sendCompletedMatch(CompletedMatch(match: Match(), events: [], ownerId: owner.uuidString))
    #expect(session.fileTransfers.isEmpty)
    #expect(try store.pending(for: owner).count == 1)
    #expect(try store.pending(for: other).isEmpty)
    session.receivedApplicationContext = [WatchMatchDelivery.ownerContextKey: owner.uuidString]
    client.flushCompletedMatches()
    #expect(session.fileTransfers.map(\.1.ownerID) == [owner])
  }
}
