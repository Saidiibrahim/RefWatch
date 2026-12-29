//
//  WatchConnectivitySyncClient.swift
//  RefWatchWatchOS
//
//  Bridges WatchConnectivity traffic for completed matches and aggregate library sync.
//

import Foundation
@preconcurrency import RefWatchCore
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

final class WatchConnectivitySyncClient: NSObject, ConnectivitySyncProvidingExtended {
  #if canImport(WatchConnectivity)
  private let session: WCSessioning?
  private let completedMatches: WatchMatchOutbox
  @MainActor private var completedMatchRetry: Task<Void, Never>?
  private let aggregateCoordinator: WatchAggregateSyncCoordinator?
  @MainActor var completedMatchOwnerDidChange: (() -> Void)?
  @MainActor private var lastAnnouncedOwnerID: UUID?
  @MainActor private var requestedAggregateOwnerID: UUID?

  private let aggregateEncoder = AggregateSyncCoding.makeEncoder()
  private let aggregateDecoder = AggregateSyncCoding.makeDecoder()
  private var lastManualStatus: ManualSyncStatusMessage?
  #endif

  @MainActor
  init(
    session: WCSessioning? = nil,
    aggregateCoordinator: WatchAggregateSyncCoordinator? = nil,
    completedMatches: WatchMatchOutbox? = nil)
  {
    #if canImport(WatchConnectivity)
    self.session = session ?? (WCSession.isSupported() ? WCSessionWrapper.shared : nil)
    self.aggregateCoordinator = aggregateCoordinator
    self.completedMatches = completedMatches ?? WatchMatchOutbox()
    #endif
    super.init()
    #if canImport(WatchConnectivity)
    self.session?.delegate = self
    self.session?.activate()
    self.applyInitialApplicationContext()
    self.flushAggregateDeltas()
    self.flushCompletedMatches()
    #endif
  }

  @MainActor
  var completedMatchOwnerID: UUID? {
    #if canImport(WatchConnectivity)
    let rawOwner = self.session?.receivedApplicationContext[WatchMatchDelivery.ownerContextKey] as? String
    return rawOwner.flatMap(UUID.init(uuidString:))
    #else
    return nil
    #endif
  }

  @MainActor
  func sendCompletedMatch(_ match: CompletedMatch) throws {
    #if canImport(WatchConnectivity)
    // A standalone result remains available in watch history.
    guard let key = WatchMatchDelivery.Key(snapshot: match) else { return }
    try self.completedMatches.enqueue(match, key: key)
    self.flushCompletedMatches()
    #endif
  }

  @MainActor
  func flushCompletedMatches() {
    #if canImport(WatchConnectivity)
    guard self.completedMatchRetry == nil,
          let session, session.canTransferFiles,
          let ownerID = self.completedMatchOwnerID else { return }
    do {
      let outstanding = session.outstandingCompletedMatches
      for (key, url) in try self.completedMatches.pending(for: ownerID) where !outstanding.contains(key) {
        session.transferCompletedMatch(url, key: key)
      }
    } catch {
      self.reportCompletedMatchError(context: "watch.completedMatch.flush")
      self.scheduleCompletedMatchRetry()
    }
    #endif
  }

  // MARK: - Schedule status update (lightweight)

  /// Sends a lightweight schedule status update to the paired iPhone.
  /// Intended for flipping a scheduled match to in_progress at kickoff.
  @MainActor
  func sendScheduleStatusUpdate(scheduledId: UUID, status: String, ownerID: UUID?) {
    #if canImport(WatchConnectivity)
    guard let session, session.canTransferFiles,
          let ownerID, ownerID == self.completedMatchOwnerID else { return }
    let payload: [String: Any] = [
      "type": "scheduleStatusUpdate",
      "scheduledId": scheduledId.uuidString,
      "status": status,
      "ownerID": ownerID.uuidString,
    ]
    if session.isReachable {
      session.sendMessage(payload) { _ in
        Task { @MainActor in
          _ = session.transferUserInfo(payload)
        }
      }
    } else {
      _ = session.transferUserInfo(payload)
    }
    #endif
  }

  #if canImport(WatchConnectivity)
  @MainActor
  func requestManualAggregateSync(reason: ManualSyncRequestMessage.Reason = .manual) {
    guard let session, session.canTransferFiles else { return }
    let message = ManualSyncRequestMessage(reason: reason)
    guard let data = try? aggregateEncoder.encode(message) else {
      NotificationCenter.default.post(
        name: .syncNonrecoverableError,
        object: nil,
        userInfo: ["error": "encode failed", "context": "watch.manualSync.encode"])
      return
    }
    let payload: [String: Any] = [
      "type": message.type,
      "payload": data,
    ]
    if session.isReachable {
      session.sendMessage(payload) { _ in
        // Only fallback to durable transfer on ERROR
        // (WCSessioning protocol internally provides replyHandler: nil)
        NotificationCenter.default.post(
          name: .syncFallbackOccurred,
          object: nil,
          userInfo: ["context": "watch.manualSync.sendMessageFallback"])
        session.transferUserInfo(payload)
      }
    } else {
      NotificationCenter.default.post(
        name: .syncFallbackOccurred,
        object: nil,
        userInfo: ["context": "watch.manualSync.unreachable"])
      session.transferUserInfo(payload)
    }
  }

  func flushAggregateDeltas() {
    Task { @MainActor [weak self] in
      guard let self else { return }
      guard let session = self.session, session.canTransferFiles,
            let coordinator = self.aggregateCoordinator,
            let ownerID = self.completedMatchOwnerID else { return }
      let envelopes = coordinator.pendingDeltaEnvelopes(for: ownerID)
      guard envelopes.isEmpty == false else { return }
      let encoder = self.aggregateEncoder
      var sent: [UUID] = []
      for envelope in envelopes {
        guard let data = try? encoder.encode(envelope) else {
          NotificationCenter.default.post(
            name: .syncNonrecoverableError,
            object: nil,
            userInfo: ["error": "delta encode failed", "context": "watch.aggregate.encodeDelta"])
          continue
        }
        let payload: [String: Any] = [
          "type": envelope.type,
          "payload": data,
        ]
        session.transferUserInfo(payload)
        sent.append(envelope.id)
      }
      if sent.isEmpty == false {
        coordinator.markDeltasAttempted(ids: sent)
      }
    }
  }

  func latestManualStatus() -> ManualSyncStatusMessage? {
    self.lastManualStatus
  }

  @MainActor
  private func applyInitialApplicationContext() {
    guard let session else { return }
    self.handleApplicationContext(session.receivedApplicationContext)
  }

  @MainActor
  private func handleApplicationContext(_ context: [String: Any]) {
    let currentOwner = self.completedMatchOwnerID
    if currentOwner != self.lastAnnouncedOwnerID {
      self.lastAnnouncedOwnerID = currentOwner
      self.requestedAggregateOwnerID = nil
      self.completedMatchOwnerDidChange?()
    }
    self.flushCompletedMatches()
    guard let currentOwner else { return }
    if (context[WatchMatchDelivery.ownerContextKey] as? String).flatMap(UUID.init(uuidString:)) == currentOwner,
       let data = context[WatchMatchDelivery.scopedAggregateSnapshot] as? Data {
      self.ingestAggregatesSnapshot(data, ownerID: currentOwner)
    }
    if self.session?.canTransferFiles == true,
       let coordinator = self.aggregateCoordinator,
       coordinator.currentStatus().libraryOwnerID != currentOwner,
       self.requestedAggregateOwnerID != currentOwner {
      self.requestedAggregateOwnerID = currentOwner
      self.requestManualAggregateSync(reason: .connectivity)
    }
  }

  @MainActor
  private func handleIncomingMessage(_ message: [String: Any]) {
    if let receipt = WatchMatchDelivery.Message.savedReceipt.key(from: message) {
      self.acknowledgeCompletedMatch(receipt)
      return
    }

    guard let type = message["type"] as? String else { return }
    switch type {
    case "syncStatus":
      guard
        let data = message["payload"] as? Data,
        let status = try? aggregateDecoder.decode(ManualSyncStatusMessage.self, from: data)
      else {
        NotificationCenter.default.post(
          name: .syncNonrecoverableError,
          object: nil,
          userInfo: ["error": "status decode failed", "context": "watch.aggregate.status.decode"])
        return
      }
      self.lastManualStatus = status
      self.aggregateCoordinator?.applyManualSyncStatus(status)
    case WatchMatchDelivery.scopedAggregateSnapshot:
      guard let currentOwner = self.completedMatchOwnerID,
            (message["ownerID"] as? String).flatMap(UUID.init(uuidString:)) == currentOwner,
            let data = message["payload"] as? Data else { return }
      self.ingestAggregatesSnapshot(data, ownerID: currentOwner)
    default:
      break
    }
  }

  @MainActor
  private func ingestAggregatesSnapshot(_ data: Data, ownerID: UUID) {
    self.aggregateCoordinator?.ingestSnapshotData(data, ownerID: ownerID)
    self.flushAggregateDeltas()
  }

  @MainActor
  func acknowledgeCompletedMatch(_ key: WatchMatchDelivery.Key) {
    do {
      try self.completedMatches.acknowledge(key)
    } catch {
      self.reportCompletedMatchError(context: "watch.completedMatch.acknowledge")
      self.scheduleCompletedMatchRetry()
    }
  }

  @MainActor
  private func scheduleCompletedMatchRetry() {
    guard self.completedMatchRetry == nil else { return }
    self.completedMatchRetry = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(30))
      guard let self, !Task.isCancelled else { return }
      self.completedMatchRetry = nil
      self.flushCompletedMatches()
    }
  }

  private func reportCompletedMatchError(context: String) {
    NotificationCenter.default.post(name: .syncNonrecoverableError, object: nil, userInfo: [
      "error": "completed match handoff failed",
      "context": context,
    ])
  }
  #endif
}

#if canImport(WatchConnectivity)
extension WatchConnectivitySyncClient: WCSessionDelegate {
  func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?)
  {
    Task { @MainActor [weak self] in self?.applyInitialApplicationContext() }
    self.flushAggregateDeltas()
  }

  func sessionReachabilityDidChange(_ session: WCSession) {
    self.flushAggregateDeltas()
    Task { @MainActor [weak self] in self?.flushCompletedMatches() }
  }

  func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
    Task { @MainActor [weak self] in self?.handleApplicationContext(applicationContext) }
  }

  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    Task { @MainActor [weak self] in self?.handleIncomingMessage(message) }
  }

  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
    Task { @MainActor [weak self] in self?.handleIncomingMessage(userInfo) }
  }

  func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
    guard WatchMatchDelivery.Message.completedMatch.key(from: fileTransfer.file.metadata ?? [:]) != nil else { return }
    if error != nil {
      self.reportCompletedMatchError(context: "watch.completedMatch.transfer")
    }
    // Transport completion does not establish that the phone saved the match.
    Task { @MainActor [weak self] in self?.scheduleCompletedMatchRetry() }
  }
}
#endif
