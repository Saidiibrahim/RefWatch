//
//  IOSConnectivitySyncClient.swift
//  RefWatchiOS
//
//  iOS WatchConnectivity receiver for completed match snapshots.
//

import Foundation
import RefWatchCore
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif
import OSLog

extension Notification.Name {
  static let matchHistoryDidChange = Notification.Name("MatchHistoryDidChange")
}

/// Receives owner-bound results and acknowledges them after saving to local history.
final class IOSConnectivitySyncClient: NSObject {
  struct WatchContextSession {
    let canDeliver: Bool
    let applicationContext: [String: Any]
    let updateApplicationContext: ([String: Any]) throws -> Void
  }

  private struct AggregateStatusSnapshot {
    let pendingSnapshotChunks: Int
    let lastSnapshotGeneratedAt: Date?
    let signedIn: Bool
    let queuedSnapshots: Int
    let queuedDeltas: Int
  }

  private let history: WatchMatchHistoryStoring
  private let auth: AuthenticationProviding
  private let scheduleStore: ScheduleStoring?
  private let mediaHandler: WorkoutMediaCommandHandling?
  private let watchMatchInbox: IOSWatchMatchInbox
  private let receiptHandler: ((WatchMatchDelivery.Key) -> Void)?
  private let diagnosticsNotifications: NotificationCenter
  private let watchContextOverride: (@MainActor () -> WatchContextSession?)?
  @MainActor private var watchContextNeedsRetry = false
  private let stateQueue = DispatchQueue(label: "IOSConnectivitySyncClient.state")
  private var signedInFlag: Bool = false
  private var snapshotOwnerID: UUID?
  private var aggregateSnapshots: [Data] = []
  private var pendingSnapshotChunks: Int = 0
  private var lastSnapshotGeneratedAt: Date?
  private var manualSyncRequestHandler: ((ManualSyncRequestMessage) -> Void)?
  private var pendingAggregateDeltas: [AggregateDeltaEnvelope] = []
  private var aggregateDeltaHandler: AggregateDeltaHandling?
  private var isProcessingAggregateDeltas = false
  @MainActor private var aggregateRetry: Task<Void, Never>?
  private let aggregateRetryDelay: Duration
  #if canImport(WatchConnectivity)
  private let queue = DispatchQueue(label: "IOSConnectivitySyncClient.decode")
  #endif

  init(
    history: WatchMatchHistoryStoring,
    auth: AuthenticationProviding,
    scheduleStore: ScheduleStoring? = nil,
    mediaHandler: WorkoutMediaCommandHandling? = nil,
    watchMatchInbox: IOSWatchMatchInbox = IOSWatchMatchInbox(),
    receiptHandler: ((WatchMatchDelivery.Key) -> Void)? = nil,
    aggregateRetryDelay: Duration = .seconds(30),
    diagnosticsNotifications: NotificationCenter = .default,
    watchContextOverride: (@MainActor () -> WatchContextSession?)? = nil)
  {
    self.history = history
    self.auth = auth
    self.scheduleStore = scheduleStore
    self.mediaHandler = mediaHandler
    self.watchMatchInbox = watchMatchInbox
    self.receiptHandler = receiptHandler
    self.aggregateRetryDelay = aggregateRetryDelay
    self.diagnosticsNotifications = diagnosticsNotifications
    self.watchContextOverride = watchContextOverride
    super.init()
  }

  @MainActor
  func activate() {
    #if canImport(WatchConnectivity)
    guard WCSession.isSupported() else { return }
    guard isSignedIn else {
      AppLog.connectivity.info("Skipping WatchConnectivity activation while signed out")
      return
    }
    WCSession.default.delegate = self
    WCSession.default.activate()
    self.refreshWatchSession()
    #endif
  }

  deinit {
    #if canImport(WatchConnectivity)
    if WCSession.isSupported() {
      // Ensure delegate does not outlive this object
      if WCSession.default.delegate === self {
        WCSession.default.delegate = nil
      }
    }
    #endif
  }

  func setManualSyncRequestHandler(_ handler: ((ManualSyncRequestMessage) -> Void)?) {
    self.stateQueue.sync {
      self.manualSyncRequestHandler = handler
    }
  }

  @MainActor
  func setAggregateDeltaHandler(_ handler: AggregateDeltaHandling?) {
    self.stateQueue.sync {
      self.aggregateDeltaHandler = handler
    }
    processPendingAggregateDeltas()
  }

  /// Queues an aggregate delta for processing once signed in and a handler is available.
  /// Exposed as internal so test targets can inject envelopes without going through WCSession.
  @MainActor
  func enqueueAggregateDelta(_ envelope: AggregateDeltaEnvelope) {
    guard self.isSignedIn, let ownerID = self.currentOwnerID, envelope.ownerID == ownerID else { return }
    self.stateQueue.sync {
      guard !self.pendingAggregateDeltas.contains(where: {
        $0.idempotencyKey == envelope.idempotencyKey && $0.ownerID == ownerID
      }) else { return }
      self.pendingAggregateDeltas.append(envelope)
    }
    self.processPendingAggregateDeltas()
  }

  @MainActor
  func enqueueAggregateSnapshots(_ snapshots: [AggregateSnapshotPayload]) {
    #if canImport(WatchConnectivity)
    guard WCSession.isSupported(), self.isSignedIn, let ownerID = self.currentOwnerID else { return }
    let encoder = AggregateSyncCoding.makeEncoder()
    var dataPayloads: [Data] = []
    for snapshot in snapshots {
      do {
        let data = try encoder.encode(snapshot)
        dataPayloads.append(data)
      } catch {
        DispatchQueue.main.async {
          self.diagnosticsNotifications.post(name: .syncNonrecoverableError, object: nil, userInfo: [
            "error": "aggregate encode failed",
            "context": "ios.aggregate.encode",
          ])
        }
        return
      }
    }

    self.stateQueue.sync {
      self.aggregateSnapshots = dataPayloads
      self.snapshotOwnerID = ownerID
      self.pendingSnapshotChunks = dataPayloads.count
      self.lastSnapshotGeneratedAt = snapshots.last?.generatedAt
    }

    flushAggregateSnapshots()
    postAggregateStatus()
    #endif
  }

  func reachabilityStatus() -> AggregateSnapshotPayload.Settings.ConnectivityStatus {
    #if canImport(WatchConnectivity)
    guard WCSession.isSupported() else { return .unknown }
    let session = WCSession.default
    switch session.activationState {
    case .inactive, .notActivated:
      return .unknown
    case .activated:
      guard session.isPaired, session.isWatchAppInstalled else { return .unknown }
      return session.isReachable ? .reachable : .unreachable
    @unknown default:
      return .unknown
    }
    #else
    return .unknown
    #endif
  }

  /// Returns real-time snapshot queue status for diagnostics and manual status messages.
  func currentSnapshotQueueStatus() -> (queuedSnapshots: Int, pendingChunks: Int, queuedDeltas: Int) {
    self.stateQueue.sync {
      (
        queuedSnapshots: self.aggregateSnapshots.count,
        pendingChunks: self.pendingSnapshotChunks,
        queuedDeltas: self.pendingAggregateDeltas.count)
    }
  }

  @MainActor
  func sendManualSyncStatus(_ status: ManualSyncStatusMessage) {
    #if canImport(WatchConnectivity)
    guard WCSession.isSupported(), self.isSignedIn, let ownerID = self.currentOwnerID else { return }
    let session = WCSession.default
    guard self.canDeliver(to: session) else { return }
    let encoder = AggregateSyncCoding.makeEncoder()
    guard let data = try? encoder.encode(status) else {
      DispatchQueue.main.async {
        self.diagnosticsNotifications.post(name: .syncNonrecoverableError, object: nil, userInfo: [
          "error": "manual status encode failed",
          "context": "ios.aggregate.status.encode",
        ])
      }
      return
    }
    let payload: [String: Any] = [
      "type": status.type,
      "payload": data,
    ]
    sendWithFallback(payload, context: "ios.aggregate.status.send", ownerID: ownerID, session: session)
    #endif
  }

  /// Releases this account's session delegate while keeping staged results available for future sign-in.
  @MainActor
  func deactivate() {
    #if canImport(WatchConnectivity)
    guard WCSession.isSupported() else { return }
    if WCSession.default.delegate === self {
      self.publishCompletedMatchOwner(clear: true)
      WCSession.default.delegate = nil
    }
    #endif
  }

  @MainActor
  func handleAuthState(_ state: AuthState) {
    switch state {
    case .signedOut:
      self.aggregateRetry?.cancel()
      self.aggregateRetry = nil
      self.stateQueue.sync {
        self.signedInFlag = false
        self.aggregateSnapshots.removeAll()
        self.snapshotOwnerID = nil
        self.pendingSnapshotChunks = 0
        self.lastSnapshotGeneratedAt = nil
        self.pendingAggregateDeltas.removeAll()
      }
      self.publishCompletedMatchOwner(clear: true)
      postAggregateStatus()
    case .signedIn:
      self.stateQueue.sync { self.signedInFlag = true }
      self.refreshWatchSession()
    }
  }
}

extension IOSConnectivitySyncClient {
  private var isSignedIn: Bool {
    self.stateQueue.sync { self.signedInFlag }
  }

  @MainActor
  private var currentOwnerID: UUID? {
    self.auth.currentUserId.flatMap(UUID.init(uuidString:))
  }

  @MainActor
  func drainWatchMatches() {
    guard self.isSignedIn, let ownerID = self.currentOwnerID else { return }
    do {
      for key in try self.watchMatchInbox.pending(for: ownerID) {
        self.saveWatchMatch(key)
      }
    } catch {
      self.reportWatchSyncError(context: "ios.watchMatch.inbox")
    }
  }

  @MainActor
  func saveWatchMatch(_ key: WatchMatchDelivery.Key) {
    guard self.isSignedIn, key.ownerID == self.currentOwnerID else { return }
    do {
      if self.watchMatchInbox.isSaved(key) {
        self.watchMatchInbox.removePending(key)
      } else {
        let snapshot = try self.watchMatchInbox.snapshot(for: key)
        guard WatchMatchDelivery.Key(snapshot: snapshot) == key else {
          self.reportWatchSyncError(context: "ios.watchMatch.identity")
          return
        }
        // No account transition can interleave with this synchronous main-actor save.
        if let saved = try self.history.saveWatchResultIfAbsent(snapshot) {
          try self.markScheduleCompleted(saved, ownerID: key.ownerID)
        }
        try self.watchMatchInbox.markSaved(key)
        NotificationCenter.default.post(name: .matchHistoryDidChange, object: nil)
      }
      self.acknowledgeWatchMatch(key)
    } catch {
      self.reportWatchSyncError(context: "ios.watchMatch.save")
    }
  }

  @MainActor
  private func acknowledgeWatchMatch(_ key: WatchMatchDelivery.Key) {
    guard key.ownerID == self.currentOwnerID else { return }
    if let receiptHandler {
      receiptHandler(key)
      return
    }
    #if canImport(WatchConnectivity)
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    guard self.canDeliver(to: session) else { return }
    session.transferUserInfo(WatchMatchDelivery.Message.savedReceipt.metadata(for: key))
    #endif
  }

  private func reportWatchSyncError(context: String, message: String = "completed match handoff failed") {
    DispatchQueue.main.async {
      self.diagnosticsNotifications.post(name: .syncNonrecoverableError, object: nil, userInfo: [
        "error": message,
        "context": context,
      ])
    }
  }

  @MainActor
  private func markScheduleCompleted(_ snapshot: CompletedMatch, ownerID: UUID) throws {
    guard let scheduleStore, let scheduledID = snapshot.scheduledMatchId,
          var schedule = scheduleStore.loadAll().first(where: { $0.id == scheduledID }),
          schedule.ownerSupabaseId.flatMap(UUID.init(uuidString:)) == ownerID,
          schedule.status == .scheduled || schedule.status == .inProgress else { return }
    schedule.status = .completed
    try scheduleStore.save(schedule)
  }

  // MARK: - Schedule status updates from Watch

  @MainActor
  private func handleScheduleStatusUpdate(_ payload: [String: Any]) {
    guard self.isSignedIn, let scheduleStore, let ownerID = self.currentOwnerID,
          (payload["ownerID"] as? String).flatMap(UUID.init(uuidString:)) == ownerID,
          payload["status"] as? String == "in_progress",
          let scheduledID = (payload["scheduledId"] as? String).flatMap(UUID.init(uuidString:)),
          var schedule = scheduleStore.loadAll().first(where: { $0.id == scheduledID }),
          schedule.ownerSupabaseId.flatMap(UUID.init(uuidString:)) == ownerID,
          schedule.status == .scheduled else { return }
    schedule.status = .inProgress
    try? scheduleStore.save(schedule)
  }

  @MainActor
  private func watchContextSession() -> WatchContextSession? {
    if let watchContextOverride { return watchContextOverride() }
    #if canImport(WatchConnectivity)
    guard WCSession.isSupported() else { return nil }
    let session = WCSession.default
    guard session.delegate === self, session.activationState == .activated else { return nil }
    return WatchContextSession(
      canDeliver: self.canDeliver(to: session),
      applicationContext: session.applicationContext,
      updateApplicationContext: session.updateApplicationContext)
    #else
    return nil
    #endif
  }

  @MainActor
  @discardableResult
  private func publishCompletedMatchOwner(clear: Bool = false, snapshot: Data? = nil, force: Bool = false) -> Bool {
    guard let session = self.watchContextSession() else { return false }
    let shouldRepublish = force || self.watchContextNeedsRetry
    let previousOwner = session.applicationContext[WatchMatchDelivery.ownerContextKey] as? String
    let previousSnapshot = session.applicationContext[WatchMatchDelivery.scopedAggregateSnapshot] as? Data
    let desiredOwner = clear || !self.isSignedIn ? "" : self.currentOwnerID?.uuidString ?? ""
    // Strip old account state even when the counterpart disappeared, if the SDK allows it.
    let owner = session.canDeliver ? desiredOwner : ""
    let needsClear = owner.isEmpty && (previousOwner?.isEmpty == false || previousSnapshot != nil)
      && (desiredOwner.isEmpty || previousOwner != desiredOwner)
    guard session.canDeliver || needsClear else { return false }
    var context: [String: Any] = [WatchMatchDelivery.ownerContextKey: owner]
    if !owner.isEmpty {
      if let snapshot {
        context[WatchMatchDelivery.scopedAggregateSnapshot] = snapshot
      } else if previousOwner == owner {
        if !shouldRepublish { return true }
        context[WatchMatchDelivery.scopedAggregateSnapshot] = previousSnapshot
      }
    } else if !shouldRepublish && !needsClear && previousOwner?.isEmpty == true {
      return true
    }
    do {
      try session.updateApplicationContext(context)
      self.watchContextNeedsRetry = false
      return session.canDeliver
    } catch {
      self.watchContextNeedsRetry = true
      self.reportWatchTransportError(
        error,
        context: "ios.watchMatch.ownerContext",
        message: owner.isEmpty ? "Could not clear the Watch account" : "Could not update the Watch account and library")
      return false
    }
  }

  @MainActor
  private func flushAggregateSnapshots(forceOwnerPublication: Bool = false) {
    #if canImport(WatchConnectivity)
    guard self.isSignedIn, let ownerID = self.currentOwnerID else {
      self.publishCompletedMatchOwner(clear: true, force: forceOwnerPublication)
      return
    }
    let snapshots = self.stateQueue.sync { self.snapshotOwnerID == ownerID ? self.aggregateSnapshots : [] }
    // Keep the batch queued if publishing fails. Activation and Watch state changes retry it.
    guard self.publishCompletedMatchOwner(snapshot: snapshots.last, force: forceOwnerPublication),
          !snapshots.isEmpty, WCSession.isSupported() else { return }
    let session = WCSession.default
    guard self.canDeliver(to: session) else { return }

    // Send each snapshot using sendMessage with fallback to transferUserInfo on error.
    // This ensures single delivery per snapshot instead of duplicate transmissions.
    for data in snapshots {
      let payload: [String: Any] = [
        "type": WatchMatchDelivery.scopedAggregateSnapshot,
        "payload": data,
        "ownerID": ownerID.uuidString,
      ]
      self.sendWithFallback(payload, context: "ios.aggregate.snapshot.send", ownerID: ownerID, session: session)
    }

    // Clear bookkeeping after handing off to WCSession.
    // This ensures diagnostics reflect reality instead of permanently showing stale counters.
    self.stateQueue.sync {
      self.aggregateSnapshots.removeAll()
      self.snapshotOwnerID = nil
      self.pendingSnapshotChunks = 0
    }
    #endif
  }

  private func postAggregateStatus() {
    let status = self.stateQueue.sync {
      AggregateStatusSnapshot(
        pendingSnapshotChunks: self.pendingSnapshotChunks,
        lastSnapshotGeneratedAt: self.lastSnapshotGeneratedAt,
        signedIn: self.signedInFlag,
        queuedSnapshots: self.aggregateSnapshots.count,
        queuedDeltas: self.pendingAggregateDeltas.count)
    }
    let connectivity = self.reachabilityStatus()
    DispatchQueue.main.async {
      self.diagnosticsNotifications.post(name: .syncStatusUpdate, object: nil, userInfo: [
        "component": "aggregateSync",
        "pendingPushes": status.pendingSnapshotChunks,
        "pendingDeletions": 0,
        "signedIn": status.signedIn,
        "timestamp": Date(),
        "pendingSnapshotChunks": status.pendingSnapshotChunks,
        "queuedSnapshots": status.queuedSnapshots,
        "queuedDeltas": status.queuedDeltas,
        "lastSnapshot": status.lastSnapshotGeneratedAt as Any,
        "connectivityStatus": connectivity.rawValue,
      ])
    }
  }

  #if canImport(WatchConnectivity)
  private func canDeliver(to session: WCSession) -> Bool {
    session.delegate === self && session.activationState == .activated
      && session.isPaired && session.isWatchAppInstalled
  }

  private func isMissingCounterpart(_ error: Error) -> Bool {
    let failure = error as NSError
    return failure.domain == WCErrorDomain && (
      failure.code == WCError.Code.deviceNotPaired.rawValue ||
        failure.code == WCError.Code.watchAppNotInstalled.rawValue)
  }
  #endif

  private func reportWatchTransportError(_ error: Error, context: String, message: String) {
    #if canImport(WatchConnectivity)
    guard !self.isMissingCounterpart(error) else { return }
    #endif
    self.reportWatchSyncError(context: context, message: message)
  }

  @MainActor
  func refreshWatchSession(forceOwnerPublication: Bool = false) {
    self.flushAggregateSnapshots(forceOwnerPublication: forceOwnerPublication)
    self.drainWatchMatches()
    self.processPendingAggregateDeltas()
    self.postAggregateStatus()
  }

  #if canImport(WatchConnectivity)
  @MainActor
  private func handleSendMessageError(
    _ error: Error,
    payload: [String: Any],
    context: String,
    ownerID: UUID,
    session: WCSession)
  {
    guard session.delegate === self, self.isSignedIn, self.currentOwnerID == ownerID,
          !self.isMissingCounterpart(error) else { return }
    guard self.canDeliver(to: session) else {
      self.reportWatchTransportError(error, context: context, message: "Could not deliver a Watch sync message")
      return
    }
    self.diagnosticsNotifications.post(name: .syncFallbackOccurred, object: nil, userInfo: ["context": context])
    session.transferUserInfo(payload)
  }

  /// Sends payload using sendMessage with fallback to transferUserInfo only on error.
  /// This ensures single delivery instead of duplicate transmissions.
  @MainActor
  private func sendWithFallback(
    _ payload: [String: Any],
    context: String,
    ownerID: UUID,
    session: WCSession)
  {
    guard self.canDeliver(to: session) else { return }
    if session.isReachable {
      session.sendMessage(
        payload,
        replyHandler: { _ in
          // Success - do nothing (no fallback needed)
        },
        errorHandler: { [weak self] error in
          // Only fallback to durable transfer on ERROR
          Task { @MainActor [weak self] in
            self?.handleSendMessageError(error, payload: payload, context: context, ownerID: ownerID, session: session)
          }
        })
    } else {
      // Not reachable - skip sendMessage entirely, use durable transfer
      self.diagnosticsNotifications.post(name: .syncFallbackOccurred, object: nil, userInfo: [
        "context": "\(context).unreachable",
      ])
      session.transferUserInfo(payload)
    }
  }
  #endif

  @MainActor
  private func processPendingAggregateDeltas() {
    guard self.aggregateRetry == nil, let ownerID = self.currentOwnerID else { return }
    let handler = self.stateQueue.sync { () -> AggregateDeltaHandling? in
      guard self.signedInFlag, let handler = self.aggregateDeltaHandler, !self.isProcessingAggregateDeltas,
            self.pendingAggregateDeltas.contains(where: { $0.ownerID == ownerID }) else { return nil }
      self.isProcessingAggregateDeltas = true
      return handler
    }

    guard let handler else { return }

    Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.stateQueue.sync { self.isProcessingAggregateDeltas = false }
        self.processPendingAggregateDeltas()
      }

      while self.currentOwnerID == ownerID, self.isSignedIn {
        let envelope = self.stateQueue.sync {
          guard self.aggregateDeltaHandler != nil else { return nil as AggregateDeltaEnvelope? }
          return self.pendingAggregateDeltas.first(where: { $0.ownerID == ownerID })
        }
        guard let envelope else { return }
        do {
          try await handler.processDelta(envelope)
        } catch {
          guard self.currentOwnerID == ownerID, self.isSignedIn else { return }
          self.retryAggregateDeltasLater()
          return
        }
        self.stateQueue.sync {
          self.pendingAggregateDeltas.removeAll {
            $0.ownerID == ownerID && $0.idempotencyKey == envelope.idempotencyKey
          }
        }
      }
    }
  }

  @MainActor
  private func retryAggregateDeltasLater() {
    self.diagnosticsNotifications.post(name: .syncFallbackOccurred, object: nil, userInfo: [
      "context": "ios.aggregate.delta.retry",
    ])
    self.aggregateRetry = Task { @MainActor [weak self, aggregateRetryDelay] in
      try? await Task.sleep(for: aggregateRetryDelay)
      guard let self, !Task.isCancelled else { return }
      self.aggregateRetry = nil
      self.processPendingAggregateDeltas()
    }
  }
}

#if canImport(WatchConnectivity)
extension IOSConnectivitySyncClient: WCSessionDelegate {
  func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?)
  {
    self.scheduleWatchRefresh(session, forceOwnerPublication: true, activationError: error)
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}

  func sessionDidDeactivate(_ session: WCSession) {
    Task { @MainActor [weak self] in
      guard let self, session.delegate === self else { return }
      self.activate()
    }
  }

  /// Handles immediate messages. Decodes off the main thread and merges on main.
  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    guard let type = message["type"] as? String else { return }

    switch type {
    case "scheduleStatusUpdate":
      Task { @MainActor [weak self] in self?.handleScheduleStatusUpdate(message) }

    case "completedMatch":
      self.quarantineLegacyWatchMatch(message)

    case "mediaCommand":
      self.handleMediaCommandPayload(message)

    case "syncRequest":
      self.handleManualSyncPayload(message)

    case "aggregateDelta":
      self.handleAggregateDeltaPayload(message)

    default:
      break
    }
  }

  /// Handles background transfers. Decodes off the main thread and merges on main.
  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
    guard let type = userInfo["type"] as? String else { return }

    switch type {
    case "scheduleStatusUpdate":
      Task { @MainActor [weak self] in self?.handleScheduleStatusUpdate(userInfo) }

    case "completedMatch":
      self.quarantineLegacyWatchMatch(userInfo)

    case "mediaCommand":
      self.handleMediaCommandPayload(userInfo)

    case "syncRequest":
      self.handleManualSyncPayload(userInfo)

    case "aggregateDelta":
      self.handleAggregateDeltaPayload(userInfo)

    default:
      break
    }
  }

  func session(_ session: WCSession, didReceive file: WCSessionFile) {
    guard let key = WatchMatchDelivery.Message.completedMatch.key(from: file.metadata ?? [:]) else { return }
    do {
      // The SDK deletes fileURL after this delegate callback returns.
      let data = try Data(contentsOf: file.fileURL, options: .mappedIfSafe)
      guard WatchMatchDelivery.Key(snapshot: try WatchMatchDelivery.decode(data)) == key else {
        self.reportWatchSyncError(context: "ios.watchMatch.metadata")
        return
      }
      try self.watchMatchInbox.stage(data, key: key)
    } catch {
      self.reportWatchSyncError(context: "ios.watchMatch.stage")
      return
    }
    Task { @MainActor [weak self] in self?.saveWatchMatch(key) }
  }

  func sessionReachabilityDidChange(_ session: WCSession) {
    self.scheduleWatchRefresh(session)
  }

  func sessionWatchStateDidChange(_ session: WCSession) {
    self.scheduleWatchRefresh(session, forceOwnerPublication: true)
  }

  private func scheduleWatchRefresh(
    _ session: WCSession,
    forceOwnerPublication: Bool = false,
    activationError: Error? = nil)
  {
    Task { @MainActor [weak self] in
      guard let self, session.delegate === self else { return }
      if let activationError {
        self.reportWatchTransportError(
          activationError, context: "ios.watchMatch.activation", message: "Could not start the Watch connection")
      }
      self.refreshWatchSession(forceOwnerPublication: forceOwnerPublication)
    }
  }

  private func quarantineLegacyWatchMatch(_ payload: [String: Any]) {
    do {
      guard let data = payload["data"] as? Data else {
        self.reportWatchSyncError(context: "ios.watchMatch.legacy")
        return
      }
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      let snapshot = try decoder.decode(CompletedMatch.self, from: data)
      try self.watchMatchInbox.quarantineLegacy(data, id: snapshot.id)
      self.diagnosticsNotifications.post(name: .syncFallbackOccurred, object: nil, userInfo: [
        "context": "ios.watchMatch.legacyUnassigned",
      ])
    } catch {
      self.reportWatchSyncError(context: "ios.watchMatch.legacy")
    }
  }

  private func handleAggregateDeltaPayload(_ payload: [String: Any]) {
    guard let data = payload["payload"] as? Data else { return }
    self.queue.async { [weak self] in
      guard let self else { return }
      guard let envelope = try? AggregateSyncCoding.makeDecoder().decode(AggregateDeltaEnvelope.self, from: data)
      else {
        self.reportWatchSyncError(context: "ios.aggregate.delta.decode", message: "invalid library change payload")
        return
      }
      Task { @MainActor [weak self] in self?.enqueueAggregateDelta(envelope) }
    }
  }

  private func handleManualSyncPayload(_ payload: [String: Any]) {
    guard let data = payload["payload"] as? Data,
          let request = try? AggregateSyncCoding.makeDecoder().decode(ManualSyncRequestMessage.self, from: data)
    else { return }
    Task { @MainActor [weak self] in
      guard let self, self.isSignedIn, self.currentOwnerID != nil else { return }
      let handler = self.stateQueue.sync { self.manualSyncRequestHandler }
      handler?(request)
    }
  }

  private func handleMediaCommandPayload(_ payload: [String: Any]) {
    guard let rawValue = payload["command"] as? String, let command = WorkoutMediaCommand(rawValue: rawValue) else {
      AppLog.connectivity.error("Received malformed media command payload")
      return
    }
    self.mediaHandler?.handle(command)
  }
}
#endif
