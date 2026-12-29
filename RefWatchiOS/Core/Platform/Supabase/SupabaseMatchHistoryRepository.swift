import Combine
import CryptoKit
import Foundation
import OSLog
import RefWatchCore
import SwiftData

@MainActor
final class BackendMatchHistoryRepository: WatchMatchHistoryStoring, MatchHistorySyncControlling, MatchRecoveryReading {
  enum SyncError: LocalizedError {
    case wrongOwner
    case deletedMatch
    case invalidLocalSnapshot
    case newerRemoteVersion
    case inconsistentUpload
    case recoveryRequired

    var errorDescription: String? {
      switch self {
      case .wrongOwner: "This match belongs to a different RefWatch account."
      case .deletedMatch: "This match has already been deleted."
      case .invalidLocalSnapshot: "The saved match could not be prepared for sync."
      case .newerRemoteVersion: "A newer version of this match is already online. Your local copy has been kept."
      case .inconsistentUpload: "The server receipt differs from the saved upload. Your local copy has been kept."
      case .recoveryRequired: "This match is saved for recovery. Open History to export the saved copy."
      }
    }
  }

  private let store: SwiftDataMatchHistoryStore
  private let api: MatchRemoteServing
  private let authStateProvider: AuthStateProviding
  private let backlog: MatchSyncBacklogStoring
  private let dateProvider: () -> Date
  private let deviceIdProvider: () -> String?
  private let pullInterval: TimeInterval
  private let initialBackoff: TimeInterval
  private let maxBackoff: TimeInterval
  private let diagnosticsNotifications: NotificationCenter
  private let log = AppLog.supabase
  private static let versionFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private var ownerUUID: UUID?
  private var sessionGeneration = UUID()
  private let recoverySessions = CurrentValueSubject<MatchRecoverySession?, Never>(nil)
  private var authCancellable: AnyCancellable?
  private var processingTask: Task<Void, Never>?
  private var retryTask: Task<Void, Never>?
  private var pullTask: Task<Void, Never>?
  private var pendingPushes: Set<UUID> = []
  private var pendingDeletions: Set<UUID> = []
  private var blockedOperations: Set<UUID> = []
  private var retryMetadata: [UUID: MatchSyncPushMetadata] = [:]
  private var remoteCursor: Date? = BackendQuery.initialCollectionSyncFloor

  init(
    store: SwiftDataMatchHistoryStore,
    authStateProvider: AuthStateProviding,
    api: MatchRemoteServing,
    backlog: MatchSyncBacklogStoring,
    dateProvider: @escaping () -> Date = Date.init,
    deviceIdProvider: @escaping () -> String? = { nil },
    pullInterval: TimeInterval = 600,
    initialBackoff: TimeInterval = 5,
    maxBackoff: TimeInterval = 300,
    diagnosticsNotifications: NotificationCenter = .default)
  {
    self.store = store
    self.authStateProvider = authStateProvider
    self.api = api
    self.backlog = backlog
    self.dateProvider = dateProvider
    self.deviceIdProvider = deviceIdProvider
    self.pullInterval = pullInterval
    self.initialBackoff = initialBackoff
    self.maxBackoff = maxBackoff
    self.diagnosticsNotifications = diagnosticsNotifications

    self.authCancellable = authStateProvider.statePublisher
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        Task { @MainActor in self?.refreshOwner() }
      }

    refreshOwner()
  }

  deinit {
    authCancellable?.cancel()
    processingTask?.cancel()
    retryTask?.cancel()
    pullTask?.cancel()
  }

  func loadAll() throws -> [CompletedMatch] {
    guard let owner = currentOwner, owner == ownerUUID else { return [] }
    return try store.loadAll().filter { $0.ownerId.flatMap(UUID.init(uuidString:)) == owner }
  }

  func save(_ match: CompletedMatch) throws {
    let owner = try ensureOwner(operation: "save match history")
    if let incomingOwner = match.ownerId, UUID(uuidString: incomingOwner) != owner {
      throw SyncError.wrongOwner
    }
    if let existing = try store.fetchRecord(id: match.id) {
      guard belongsTo(existing, owner: owner) else { throw SyncError.wrongOwner }
      guard existing.deletedAt == nil else { throw SyncError.deletedMatch }
      guard existing.recoveryReason == nil else { throw SyncError.recoveryRequired }
    }
    var snapshot = match
    snapshot.ownerId = owner.uuidString
    try store.save(snapshot)
    if try store.fetchRecord(id: match.id)?.needsRemoteSync == true {
      pendingPushes.insert(match.id)
      scheduleProcessing()
    }
    publishSyncStatus()
  }

  func saveWatchResultIfAbsent(_ match: CompletedMatch) throws -> CompletedMatch? {
    let owner = try ensureOwner(operation: "receive watch match history")
    guard match.ownerId.flatMap(UUID.init(uuidString:)) == owner else { throw SyncError.wrongOwner }
    if let existing = try store.fetchRecord(id: match.id) {
      guard belongsTo(existing, owner: owner) else { throw SyncError.wrongOwner }
      guard existing.deletedAt == nil else { return nil }
      guard let snapshot = SwiftDataMatchHistoryStore.decode(existing.payload) else {
        throw SyncError.invalidLocalSnapshot
      }
      return snapshot
    }
    try save(match)
    return match
  }

  func delete(id: UUID) throws {
    let owner = try ensureOwner(operation: "delete match history")
    guard let record = try store.fetchRecord(id: id) else { return }
    guard belongsTo(record, owner: owner) else { throw SyncError.wrongOwner }
    guard record.recoveryReason == nil else { throw SyncError.recoveryRequired }
    try markDeleted([record])
  }

  func wipeAll() throws {
    let owner = try ensureOwner(operation: "wipe match history")
    try markDeleted(store.fetchAllRecords().filter { belongsTo($0, owner: owner) && $0.recoveryReason == nil })
  }

  func requestManualSync() -> Bool {
    guard let owner = try? ensureOwner(operation: "sync match history") else { return false }
    do {
      try restoreQueue(owner: owner)
    } catch {
      log.error("Match sync could not read the local queue: \(error.localizedDescription, privacy: .public)")
      return false
    }
    for id in pendingPushes.union(pendingDeletions) {
      clearRetry(id)
    }
    scheduleProcessing()
    startPulling()
    publishSyncStatus()
    return true
  }
}

extension BackendMatchHistoryRepository {
  var recoverySession: MatchRecoverySession? {
    guard let ownerUUID, ownerUUID == currentOwner else { return nil }
    return .init(ownerId: ownerUUID, generation: sessionGeneration)
  }

  var recoverySessionPublisher: AnyPublisher<MatchRecoverySession?, Never> {
    recoverySessions.removeDuplicates().eraseToAnyPublisher()
  }

  func recoverySummaries() throws -> [MatchRecoverySummary] {
    guard let session = recoverySession else { return [] }
    return try store.fetchRecoveryRecords().filter { belongsTo($0, owner: session.ownerId) }.map { record in
      let snapshot = try? recoverySnapshot(record, owner: session.ownerId)
      let reason = record.recoveryReason.flatMap(MatchRecoveryReason.init(rawValue:)) ?? .needsAttention
      return .init(id: record.id, homeTeam: snapshot?.match.homeTeam ?? record.homeTeam,
        awayTeam: snapshot?.match.awayTeam ?? record.awayTeam, homeScore: snapshot?.match.homeScore ?? record.homeScore,
        awayScore: snapshot?.match.awayScore ?? record.awayScore,
        completedAt: snapshot?.completedAt ?? record.completedAt, eventCount: snapshot?.events.count, reason: reason)
    }.sorted { $0.completedAt > $1.completedAt }
  }

  func recoveryExport(id: UUID, session: MatchRecoverySession) throws -> Data {
    guard session == recoverySession else { throw SyncError.wrongOwner }
    guard let record = try store.fetchRecord(id: id), belongsTo(record, owner: session.ownerId),
          record.recoveryReason != nil else { throw SyncError.invalidLocalSnapshot }
    var snapshot = try recoverySnapshot(record, owner: session.ownerId)
    snapshot.ownerId = nil
    return try SwiftDataMatchHistoryStore.encode(snapshot)
  }

  private func recoverySnapshot(_ record: CompletedMatchRecord, owner: UUID) throws -> CompletedMatch {
    guard let snapshot = SwiftDataMatchHistoryStore.decode(record.payload), snapshot.id == record.id,
          snapshot.ownerId.flatMap(UUID.init(uuidString:)) == owner else {
      throw SyncError.invalidLocalSnapshot
    }
    return snapshot
  }
}

extension BackendMatchHistoryRepository {
  private var currentOwner: UUID? {
    authStateProvider.currentUserId.flatMap(UUID.init(uuidString:))
  }

  private func ensureOwner(operation: String) throws -> UUID {
    refreshOwner()
    guard let ownerUUID else { throw PersistenceAuthError.signedOut(operation: operation) }
    return ownerUUID
  }

  private func belongsTo(_ record: CompletedMatchRecord, owner: UUID) -> Bool {
    record.ownerId.flatMap(UUID.init(uuidString:)) == owner
  }

  private func isCurrent(_ owner: UUID, _ generation: UUID) -> Bool {
    !Task.isCancelled && ownerUUID == owner && currentOwner == owner && sessionGeneration == generation
  }

  private func refreshOwner() {
    let owner = currentOwner
    guard ownerUUID != owner else { return }
    ownerUUID = owner
    sessionGeneration = UUID()
    recoverySessions.send(recoverySession)
    processingTask?.cancel()
    processingTask = nil
    retryTask?.cancel()
    retryTask = nil
    pullTask?.cancel()
    pullTask = nil
    remoteCursor = BackendQuery.initialCollectionSyncFloor
    pendingPushes.removeAll()
    pendingDeletions.removeAll()
    blockedOperations.removeAll()
    retryMetadata.removeAll()

    if let owner {
      retryMetadata = backlog.loadPendingPushMetadata()
      do {
        try restoreQueue(owner: owner)
        scheduleProcessing()
      } catch {
        log.error("Match sync could not restore the local queue: \(error.localizedDescription, privacy: .public)")
      }
      startPulling()
    }
    publishSyncStatus()
  }

  private func startPulling() {
    pullTask?.cancel()
    guard let owner = ownerUUID else { return }
    let generation = sessionGeneration
    let delay = UInt64(pullInterval * 1_000_000_000)
    pullTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.runPull(owner: owner, generation: generation)
        do { try await Task.sleep(nanoseconds: delay) } catch { return }
      }
    }
  }

  private func runPull(owner: UUID, generation: UUID) async {
    guard isCurrent(owner, generation) else { return }
    do {
      try await pullRemoteUpdates(for: owner, generation: generation)
    } catch {
      guard isCurrent(owner, generation) else { return }
      log.error("Match history pull failed: \(error.localizedDescription, privacy: .public)")
    }
  }
}

extension BackendMatchHistoryRepository {
  private func restoreQueue(owner: UUID) throws {
    let records = try store.fetchAllRecords().filter { belongsTo($0, owner: owner) }
    pendingPushes = Set(records.filter {
      $0.deletedAt == nil && $0.needsRemoteSync && $0.recoveryReason == nil
    }.map(\.id))
    pendingDeletions = Set(records.filter { $0.deletedAt != nil && $0.needsRemoteDeletion == true }.map(\.id))
    for stale in Set(retryMetadata.keys).subtracting(pendingPushes.union(pendingDeletions)) {
      clearRetry(stale)
    }
  }

  private func markDeleted(_ records: [CompletedMatchRecord]) throws {
    let active = records.filter { $0.deletedAt == nil }
    guard !active.isEmpty else { return }
    let now = dateProvider()
    for record in active {
      markTombstone(record, deletedAt: now, preservePayload: false)
      record.needsRemoteDeletion = true
    }
    try commitLocalState()
    for record in active {
      pendingPushes.remove(record.id)
      clearRetry(record.id)
      if record.needsRemoteDeletion == true { pendingDeletions.insert(record.id) }
    }
    scheduleProcessing()
    NotificationCenter.default.post(name: .matchHistoryDidChange, object: nil)
    publishSyncStatus()
  }

  private func markTombstone(_ record: CompletedMatchRecord, deletedAt: Date, preservePayload: Bool) {
    record.deletedAt = deletedAt
    record.needsRemoteSync = false
    record.pendingUpload = nil
    record.recoveryReason = preservePayload ? MatchRecoveryReason.removedOnline.rawValue : nil
    record.completedAt = deletedAt
    record.homeTeam = ""
    record.awayTeam = ""
    record.homeScore = 0
    record.awayScore = 0
    record.homeTeamId = nil
    record.awayTeamId = nil
    record.competitionId = nil
    record.competitionName = nil
    record.venueId = nil
    record.venueName = nil
    record.sourceDeviceId = nil
    if !preservePayload { record.payload = Data() }
  }

  private func scheduleProcessing() {
    retryTask?.cancel()
    retryTask = nil
    guard processingTask == nil, let owner = ownerUUID else { return }
    let generation = sessionGeneration
    processingTask = Task { [weak self] in
      await self?.drainQueue(owner: owner, generation: generation)
    }
  }

  private func drainQueue(owner: UUID, generation: UUID) async {
    defer {
      if sessionGeneration == generation {
        processingTask = nil
        if isCurrent(owner, generation) { scheduleNextRetry() }
      }
    }

    while isCurrent(owner, generation) {
      let now = dateProvider()
      let ready: (UUID) -> Bool = { id in
        !self.blockedOperations.contains(id) && (self.retryMetadata[id]?.nextAttempt ?? now) <= now
      }
      if let id = pendingDeletions.first(where: ready) {
        pendingDeletions.remove(id)
        await processDeletion(id, owner: owner, generation: generation)
      } else if let id = pendingPushes.first(where: ready) {
        pendingPushes.remove(id)
        await processUpload(id, owner: owner, generation: generation)
      } else {
        break
      }
    }
    publishSyncStatus()
  }

  private func scheduleNextRetry() {
    let queued = pendingPushes.union(pendingDeletions).subtracting(blockedOperations)
    guard let next = queued.compactMap({ retryMetadata[$0]?.nextAttempt }).min() else { return }
    let delay = UInt64(max(0, next.timeIntervalSince(dateProvider())) * 1_000_000_000)
    retryTask = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: delay) } catch { return }
      self?.scheduleProcessing()
    }
  }

  private func clearRetry(_ id: UUID) {
    blockedOperations.remove(id)
    retryMetadata.removeValue(forKey: id)
    backlog.removePendingPushMetadata(for: id)
  }

  private func queueRetry(_ id: UUID, deletion: Bool, error: Error) {
    if deletion { pendingDeletions.insert(id) } else { pendingPushes.insert(id) }
    let previous = retryMetadata[id]?.retryCount ?? 0
    let attempt = min(previous + 1, 10)
    let delay = min(maxBackoff, initialBackoff * pow(2, Double(attempt - 1)))
    let metadata = MatchSyncPushMetadata(retryCount: attempt, nextAttempt: dateProvider().addingTimeInterval(delay))
    retryMetadata[id] = metadata
    backlog.updatePendingPushMetadata(metadata, for: id)
    log.error("Match sync attempt failed: \(error.localizedDescription, privacy: .public)")
  }

  private func publishSyncStatus() {
    var info: [String: Any] = [
      "component": "match_history",
      "pendingPushes": pendingPushes.count,
      "pendingDeletions": pendingDeletions.count,
      "signedIn": ownerUUID != nil,
      "timestamp": dateProvider(),
    ]
    if let next = retryMetadata.filter({ !blockedOperations.contains($0.key) }).values.map(\.nextAttempt).min() {
      info["nextRetry"] = next
    }
    diagnosticsNotifications.post(name: .syncStatusUpdate, object: nil, userInfo: info)
  }

  private func commitLocalState() throws {
    do {
      try store.context.save()
    } catch {
      store.context.rollback()
      throw error
    }
  }
}

extension BackendMatchHistoryRepository {
  private func processUpload(_ id: UUID, owner: UUID, generation: UUID) async {
    do {
      guard let record = try store.fetchRecord(id: id), belongsTo(record, owner: owner),
            record.deletedAt == nil, record.needsRemoteSync, record.recoveryReason == nil else { return }
      let upload = try prepareUpload(record, owner: owner)
      try await sendUpload(upload, record: record, owner: owner, generation: generation)
    } catch {
      guard isCurrent(owner, generation) else { return }
      // A delete may have been saved while the acknowledgement was in flight.
      if let record = try? store.fetchRecord(id: id), belongsTo(record, owner: owner) {
        if record.deletedAt != nil {
          if record.needsRemoteDeletion == true { pendingDeletions.insert(id) }
          return
        }
        if let failure = error as? BackendAPIError, case .validation(message: "match_deleted", details: _) = failure {
          markTombstone(record, deletedAt: dateProvider(), preservePayload: true)
          record.needsRemoteDeletion = false
          do {
            try commitLocalState()
            clearRetry(id)
            reportMatchSyncFailure(SyncError.deletedMatch, operation: "ingest (unsent result retained)", matchId: id)
            NotificationCenter.default.post(name: .matchHistoryDidChange, object: nil)
            return
          } catch {
            queueRetry(id, deletion: false, error: error)
            return
          }
        }
        if let failure = error as? BackendAPIError, case let .validation(message, _) = failure,
           let reason = durableRecoveryReason(for: message) {
          record.recoveryReason = reason.rawValue
          do {
            try commitLocalState()
            // A second local save may have queued this match while the first
            // request was in flight. Leave both the draft and receipt intact.
            pendingPushes.remove(id)
            clearRetry(id)
            let error: SyncError = reason == .newerOnlineResult ? .newerRemoteVersion : .inconsistentUpload
            reportMatchSyncFailure(error, operation: "ingest", matchId: id)
            NotificationCenter.default.post(name: .matchHistoryDidChange, object: nil)
            return
          } catch {
            queueRetry(id, deletion: false, error: error)
            return
          }
        }
      }
      queueRetry(id, deletion: false, error: error)
      if let error = error as? BackendAPIError, case let .validation(message, _) = error,
         message != "idempotency_in_progress" {
        blockedOperations.insert(id)
        reportMatchSyncFailure(error, operation: "ingest", matchId: id)
      } else if error is SyncError || error is DecodingError {
        blockedOperations.insert(id)
        reportMatchSyncFailure(error, operation: "prepare upload", matchId: id)
      }
    }
  }

  private func durableRecoveryReason(for message: String?) -> MatchRecoveryReason? {
    switch message {
    case "match_version_conflict": .newerOnlineResult
    case "idempotency_conflict": .receiptMismatch
    default: nil
    }
  }

  private func prepareUpload(_ record: CompletedMatchRecord, owner: UUID) throws -> MatchRemoteContract.PendingUpload {
    if let pending = record.pendingUpload {
      return try SwiftDataMatchHistoryStore.decoder().decode(MatchRemoteContract.PendingUpload.self, from: pending)
    }
    guard let snapshot = SwiftDataMatchHistoryStore.decode(record.payload) else {
      throw SyncError.invalidLocalSnapshot
    }
    if record.sourceDeviceId == nil { record.sourceDeviceId = deviceIdProvider() }
    let upload = MatchRemoteContract.PendingUpload(
      id: UUID(),
      request: makeMatchBundleRequest(for: record, snapshot: snapshot, ownerUUID: owner),
      snapshotDigest: Data(SHA256.hash(data: record.payload)))
    record.pendingUpload = try SwiftDataMatchHistoryStore.encoder().encode(upload)
    try commitLocalState()
    return upload
  }

  private func sendUpload(
    _ upload: MatchRemoteContract.PendingUpload,
    record: CompletedMatchRecord,
    owner: UUID,
    generation: UUID
  ) async throws {
    guard isCurrent(owner, generation), upload.request.match.ownerId == owner,
          upload.request.match.id == record.id else { throw SyncError.wrongOwner }
    let result = try await api.ingestMatchBundle(upload)
    guard isCurrent(owner, generation) else { return }
    guard result.matchId == record.id else { throw BackendAPIError.invalidResponse }

    // A local or remote tombstone committed while this request was in flight.
    guard record.deletedAt == nil else { return }
    record.remoteUpdatedAt = result.updatedAt
    record.lastSyncedAt = dateProvider()
    record.pendingUpload = nil
    record.needsRemoteSync = upload.snapshotDigest != Data(SHA256.hash(data: record.payload))
    try commitLocalState()
    clearRetry(record.id)
    if record.needsRemoteSync { pendingPushes.insert(record.id) }
    NotificationCenter.default.post(name: .matchHistoryDidChange, object: nil)
  }

  private func processDeletion(_ id: UUID, owner: UUID, generation: UUID) async {
    do {
      guard let record = try store.fetchRecord(id: id), belongsTo(record, owner: owner),
            record.deletedAt != nil, record.needsRemoteDeletion == true else { return }
      guard isCurrent(owner, generation) else { return }
      try await api.deleteMatch(id: id)
      guard isCurrent(owner, generation) else { return }
      record.needsRemoteDeletion = false
      try commitLocalState()
      clearRetry(id)
    } catch {
      guard isCurrent(owner, generation) else { return }
      queueRetry(id, deletion: true, error: error)
    }
  }

  private func pullRemoteUpdates(for ownerUUID: UUID, generation: UUID) async throws {
    let remoteBundles = try await api.fetchMatchBundles(
      ownerId: ownerUUID,
      updatedAfter: BackendQuery.collectionPullCursor(from: self.remoteCursor))
    guard isCurrent(ownerUUID, generation), !remoteBundles.isEmpty else { return }
    guard remoteBundles.allSatisfy({ $0.match.ownerId == ownerUUID }) else { throw SyncError.wrongOwner }

    var changed: [UUID] = []
    var retainedConflicts: [UUID] = []
    do {
      for bundle in remoteBundles {
        let remote = bundle.match
        let existing = try store.fetchRecord(id: remote.id)
        if let existing, !belongsTo(existing, owner: ownerUUID) { continue }
        if let deletedAt = remote.deletedAt {
          guard BackendQuery.shouldApplyCollectionRow(
            updatedAt: remote.updatedAt, over: existing?.remoteUpdatedAt) else { continue }
          if let existing {
            if existing.needsRemoteSync { retainedConflicts.append(remote.id) }
            let preservePayload = existing.needsRemoteSync || (existing.deletedAt != nil && !existing.payload.isEmpty)
            markTombstone(existing, deletedAt: deletedAt, preservePayload: preservePayload)
            existing.remoteUpdatedAt = remote.updatedAt
            existing.needsRemoteDeletion = false
          } else {
            let tombstone = CompletedMatchRecord(
              id: remote.id, completedAt: deletedAt, ownerId: ownerUUID.uuidString,
              homeTeam: "", awayTeam: "", homeScore: 0, awayScore: 0,
              payload: Data(), remoteUpdatedAt: remote.updatedAt)
            tombstone.deletedAt = deletedAt
            store.context.insert(tombstone)
          }
        } else if let record = existing {
          guard record.deletedAt == nil, BackendQuery.shouldApplyCollectionRow(
            updatedAt: remote.updatedAt, over: record.remoteUpdatedAt,
            localNeedsRemoteSync: record.needsRemoteSync) else { continue }
          record.payload = try SwiftDataMatchHistoryStore.encode(makeCompletedMatch(from: bundle))
          record.completedAt = remote.completedAt
          record.homeTeam = remote.homeTeamName
          record.awayTeam = remote.awayTeamName
          record.homeScore = remote.homeScore
          record.awayScore = remote.awayScore
          record.homeTeamId = remote.homeTeamId
          record.awayTeamId = remote.awayTeamId
          record.competitionId = remote.competitionId
          record.competitionName = remote.competitionName
          record.venueId = remote.venueId
          record.venueName = remote.venueName
          record.remoteUpdatedAt = remote.updatedAt
          record.lastSyncedAt = dateProvider()
          record.sourceDeviceId = remote.sourceDeviceId ?? record.sourceDeviceId
        } else {
          store.context.insert(try createRemoteRecord(bundle))
        }
        changed.append(remote.id)
      }
      if !changed.isEmpty { try store.context.save() }
    } catch {
      store.context.rollback()
      throw error
    }

    if !changed.isEmpty {
      for id in changed {
        pendingPushes.remove(id)
        pendingDeletions.remove(id)
        clearRetry(id)
      }
      for id in retainedConflicts {
        reportMatchSyncFailure(SyncError.deletedMatch, operation: "pull (unsent result retained)", matchId: id)
      }
      NotificationCenter.default.post(name: .matchHistoryDidChange, object: nil)
    }

    if let maxDate = remoteBundles.map(\.match.updatedAt).max() {
      self.remoteCursor = max(self.remoteCursor ?? maxDate, maxDate)
    }
    self.publishSyncStatus()
  }
}

// MARK: - Helpers

extension BackendMatchHistoryRepository {
  private func reportMatchSyncFailure(_ error: Error, operation: String, matchId: UUID) {
    diagnosticsNotifications.post(
      name: .syncNonrecoverableError,
      object: nil,
      userInfo: [
        "error": "Match \(operation) failed: \(error.localizedDescription) [match_id=\(matchId.uuidString)]",
        "context": "match_history.sync",
      ])
  }

  private func makeMatchBundleRequest(
    for record: CompletedMatchRecord,
    snapshot: CompletedMatch,
    ownerUUID: UUID) -> MatchRemoteContract.MatchBundleRequest
  {
    let match = snapshot.match
    let matchPayload = MatchRemoteContract.MatchBundleRequest.MatchPayload(
      id: snapshot.id,
      ownerId: ownerUUID,
      status: "completed",
      scheduledMatchId: match.scheduledMatchId,
      startedAt: match.startTime,
      completedAt: snapshot.completedAt,
      durationSeconds: Int(match.duration.rounded()),
      numberOfPeriods: max(1, match.numberOfPeriods),
      regulationMinutes: Int(match.duration / 60),
      halfTimeMinutes: Int(match.halfTimeLength / 60),
      competitionId: match.competitionId,
      competitionName: match.competitionName,
      venueId: match.venueId,
      venueName: match.venueName,
      homeTeamId: match.homeTeamId,
      homeTeamName: match.homeTeam,
      awayTeamId: match.awayTeamId,
      awayTeamName: match.awayTeam,
      extraTimeEnabled: match.hasExtraTime,
      extraTimeHalfMinutes: match.hasExtraTime ? Int(match.extraTimeHalfLength / 60) : nil,
      penaltiesEnabled: match.hasPenalties,
      penaltyInitialRounds: match.penaltyInitialRounds,
      homeScore: match.homeScore,
      awayScore: match.awayScore,
      finalScore: self.makeFinalScorePayload(from: match),
      sourceDeviceId: record.sourceDeviceId)

    let periodSummaries = self.makePeriodSummaries(
      for: match,
      events: snapshot.events)
    let periods = periodSummaries.map { summary in
      MatchRemoteContract.MatchBundleRequest.PeriodPayload(
        id: periodID(matchID: snapshot.id, index: summary.index),
        matchId: snapshot.id,
        index: summary.index,
        regulationSeconds: summary.regulationSeconds,
        addedTimeSeconds: summary.addedTimeSeconds,
        result: summary.partialScore.map { score in
          MatchRemoteContract.MatchBundleRequest.PeriodResultPayload(
            homeScore: score.home,
            awayScore: score.away)
        })
    }

    let events = snapshot.events.map { event in
      MatchRemoteContract.MatchBundleRequest.EventPayload(
        id: event.id,
        matchId: snapshot.id,
        occurredAt: event.actualTime,
        periodIndex: event.period,
        clockSeconds: clockSeconds(for: event, match: match),
        matchTimeLabel: event.matchTime,
        eventType: supabaseEventType(for: event),
        payload: event,
        teamSide: supabaseTeamSide(for: event.team),
        teamId: event.teamId,
        teamMemberId: event.teamMemberId)
    }

    let metrics = self.makeMetricsPayload(
      ownerId: ownerUUID,
      matchPayload: matchPayload,
      match: match,
      periodSummaries: periodSummaries,
      events: snapshot.events)

    return MatchRemoteContract.MatchBundleRequest(
      match: matchPayload,
      periods: periods,
      events: events,
      metrics: metrics,
      baseUpdatedAt: record.remoteUpdatedAt.map(Self.versionFormatter.string(from:)))
  }

  private func periodID(matchID: UUID, index: Int) -> UUID {
    let key = "refwatch:match-period:\(matchID.uuidString):\(index)"
    var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x80
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
    ))
  }

  private func makeMetricsPayload(
    ownerId: UUID,
    matchPayload: MatchRemoteContract.MatchBundleRequest.MatchPayload,
    match: Match,
    periodSummaries: [PeriodSummary],
    events: [MatchEventRecord]) -> MatchRemoteContract.MatchBundleRequest.MetricsPayload
  {
    let finalScore = matchPayload.finalScore
    let homeYellow = finalScore?.homeYellowCards ?? match.homeYellowCards
    let awayYellow = finalScore?.awayYellowCards ?? match.awayYellowCards
    let homeRed = finalScore?.homeRedCards ?? match.homeRedCards
    let awayRed = finalScore?.awayRedCards ?? match.awayRedCards
    let yellowCards = homeYellow + awayYellow
    let redCards = homeRed + awayRed
    let homeCards = homeYellow + homeRed
    let awayCards = awayYellow + awayRed

    let penaltyStats = penaltyStats(from: events)
    let avgAddedSeconds = averageAddedTime(in: periodSummaries)
    let extraTimeMinutes = matchPayload.extraTimeHalfMinutes.map { $0 * 2 }

    return MatchRemoteContract.MatchBundleRequest.MetricsPayload(
      matchId: matchPayload.id,
      ownerId: ownerId,
      regulationMinutes: matchPayload.regulationMinutes,
      halfTimeMinutes: matchPayload.halfTimeMinutes,
      extraTimeMinutes: extraTimeMinutes,
      penaltiesEnabled: matchPayload.penaltiesEnabled,
      totalGoals: matchPayload.homeScore + matchPayload.awayScore,
      totalCards: yellowCards + redCards,
      totalPenalties: penaltyStats.attempts,
      yellowCards: yellowCards,
      redCards: redCards,
      homeCards: homeCards,
      awayCards: awayCards,
      homeSubstitutions: finalScore?.homeSubstitutions ?? match.homeSubs,
      awaySubstitutions: finalScore?.awaySubstitutions ?? match.awaySubs,
      penaltiesScored: penaltyStats.scored,
      penaltiesMissed: penaltyStats.missed,
      avgAddedTimeSeconds: avgAddedSeconds)
  }

  private func makeFinalScorePayload(from match: Match) -> MatchRemoteContract.MatchBundleRequest
  .FinalScorePayload {
    MatchRemoteContract.MatchBundleRequest.FinalScorePayload(
      home: match.homeScore,
      away: match.awayScore,
      homeYellowCards: match.homeYellowCards,
      awayYellowCards: match.awayYellowCards,
      homeRedCards: match.homeRedCards,
      awayRedCards: match.awayRedCards,
      homeSubstitutions: match.homeSubs,
      awaySubstitutions: match.awaySubs)
  }

  private func makePeriodSummaries(
    for match: Match,
    events: [MatchEventRecord]) -> [PeriodSummary]
  {
    let indices = periodIndices(from: events, match: match)
    var summaries: [PeriodSummary] = []
    for index in indices {
      let regulation = regulationSeconds(for: index, match: match)
      let periodEvents = events.filter { $0.period == index }
      let maxClock = periodEvents.map { clockSeconds(for: $0, match: match) }.max() ?? 0
      let added = max(0, maxClock - regulation)
      let partial = self.partialScore(upTo: index, events: events)
      summaries.append(PeriodSummary(
        index: index,
        regulationSeconds: regulation,
        addedTimeSeconds: added,
        partialScore: partial))
    }
    // Ensure summaries are sorted by index
    return summaries.sorted(by: { $0.index < $1.index })
  }

  private func partialScore(upTo period: Int, events: [MatchEventRecord]) -> (home: Int, away: Int)? {
    guard period > 0 else { return nil }
    var home = 0
    var away = 0
    for event in events where event.period <= period {
      if case let .goal(details) = event.eventType {
        let scoringSide: TeamSide? = if details.goalType == .ownGoal {
          event.team?.opponent
        } else {
          event.team
        }
        switch scoringSide {
        case .home?: home += 1
        case .away?: away += 1
        default: break
        }
      }
    }
    return (home, away)
  }

  private func createRemoteRecord(_ bundle: MatchRemoteContract.RemoteMatchBundle) throws -> CompletedMatchRecord {
    let snapshot = makeCompletedMatch(from: bundle)
    let payload = try SwiftDataMatchHistoryStore.encode(snapshot)
    return CompletedMatchRecord(
      id: snapshot.id,
      completedAt: snapshot.completedAt,
      ownerId: snapshot.ownerId,
      homeTeam: snapshot.match.homeTeam,
      awayTeam: snapshot.match.awayTeam,
      homeScore: snapshot.match.homeScore,
      awayScore: snapshot.match.awayScore,
      homeTeamId: snapshot.match.homeTeamId,
      awayTeamId: snapshot.match.awayTeamId,
      competitionId: snapshot.match.competitionId,
      competitionName: snapshot.match.competitionName,
      venueId: snapshot.match.venueId,
      venueName: snapshot.match.venueName,
      payload: payload,
      remoteUpdatedAt: bundle.match.updatedAt,
      needsRemoteSync: false,
      lastSyncedAt: self.dateProvider(),
      sourceDeviceId: bundle.match.sourceDeviceId)
  }

  private func makeCompletedMatch(from bundle: MatchRemoteContract.RemoteMatchBundle) -> CompletedMatch {
    let remote = bundle.match
    var match = Match(
      id: remote.id,
      scheduledMatchId: remote.scheduledMatchId,
      homeTeam: remote.homeTeamName,
      awayTeam: remote.awayTeamName,
      duration: remote.durationSeconds.map { TimeInterval($0) }
        ?? remote.regulationMinutes.map { TimeInterval($0 * 60) } ?? 90 * 60,
      numberOfPeriods: max(1, remote.numberOfPeriods),
      halfTimeLength: remote.halfTimeMinutes.map { TimeInterval($0 * 60) } ?? 15 * 60,
      extraTimeHalfLength: remote.extraTimeHalfMinutes.map { TimeInterval($0 * 60) } ?? 0,
      hasExtraTime: remote.extraTimeEnabled,
      hasPenalties: remote.penaltiesEnabled,
      penaltyInitialRounds: remote.penaltyInitialRounds)
    match.startTime = remote.startedAt
    match.homeScore = remote.homeScore
    match.awayScore = remote.awayScore
    match.homeTeamId = remote.homeTeamId
    match.awayTeamId = remote.awayTeamId
    match.competitionId = remote.competitionId
    match.competitionName = remote.competitionName
    match.venueId = remote.venueId
    match.venueName = remote.venueName

    if let final = remote.finalScore {
      match.homeYellowCards = final.homeYellowCards
      match.awayYellowCards = final.awayYellowCards
      match.homeRedCards = final.homeRedCards
      match.awayRedCards = final.awayRedCards
      match.homeSubs = final.homeSubstitutions
      match.awaySubs = final.awaySubstitutions
    } else {
      let stats = deriveStats(from: bundle.events)
      match.homeYellowCards = stats.homeYellow
      match.awayYellowCards = stats.awayYellow
      match.homeRedCards = stats.homeRed
      match.awayRedCards = stats.awayRed
      match.homeSubs = stats.homeSubs
      match.awaySubs = stats.awaySubs
    }

    let events = bundle.events.compactMap { self.makeEvent(from: $0) }

    return CompletedMatch(
      id: remote.id,
      completedAt: remote.completedAt,
      match: match,
      events: events,
      ownerId: remote.ownerId.uuidString)
  }

  private func makeEvent(from remote: MatchRemoteContract.RemoteEvent) -> MatchEventRecord? {
    if let payload = remote.payload {
      return MatchEventRecord(
        id: remote.id,
        timestamp: payload.timestamp,
        actualTime: remote.occurredAt,
        matchTime: remote.matchTimeLabel,
        period: remote.periodIndex,
        eventType: payload.eventType,
        team: remote.teamSide.flatMap(domainTeamSide) ?? payload.team,
        teamId: remote.teamId,
        teamMemberId: remote.teamMemberId,
        details: payload.details)
    }

    guard let eventType = domainEventType(from: remote.eventType) else { return nil }
    return MatchEventRecord(
      id: remote.id,
      timestamp: remote.occurredAt,
      actualTime: remote.occurredAt,
      matchTime: remote.matchTimeLabel,
      period: remote.periodIndex,
      eventType: eventType,
      team: remote.teamSide.flatMap(domainTeamSide),
      teamId: remote.teamId,
      teamMemberId: remote.teamMemberId,
      details: .general)
  }
}

// MARK: - Derived Helpers

extension BackendMatchHistoryRepository {
  fileprivate struct PeriodSummary {
    let index: Int
    let regulationSeconds: Int
    let addedTimeSeconds: Int
    let partialScore: (home: Int, away: Int)?
  }

  fileprivate struct DerivedStats {
    let homeYellow: Int
    let awayYellow: Int
    let homeRed: Int
    let awayRed: Int
    let homeSubs: Int
    let awaySubs: Int
  }

  fileprivate struct PenaltyStats {
    let attempts: Int
    let scored: Int
    let missed: Int
  }

  private func deriveStats(from events: [MatchRemoteContract.RemoteEvent]) -> DerivedStats {
    var homeYellow = 0
    var awayYellow = 0
    var homeRed = 0
    var awayRed = 0
    var homeSubs = 0
    var awaySubs = 0

    for remote in events {
      guard let team = remote.teamSide.flatMap(domainTeamSide) else { continue }
      switch remote.eventType {
      case "card_yellow":
        if team == .home { homeYellow += 1 } else { awayYellow += 1 }
      case "card_red", "card_second_yellow":
        if team == .home { homeRed += 1 } else { awayRed += 1 }
      case "substitution":
        if team == .home { homeSubs += 1 } else { awaySubs += 1 }
      default:
        continue
      }
    }

    return DerivedStats(
      homeYellow: homeYellow,
      awayYellow: awayYellow,
      homeRed: homeRed,
      awayRed: awayRed,
      homeSubs: homeSubs,
      awaySubs: awaySubs)
  }

  private func penaltyStats(from events: [MatchEventRecord]) -> PenaltyStats {
    var attempts = 0
    var scored = 0
    var missed = 0
    var sawExplicitAttempts = false

    for event in events {
      switch event.eventType {
      case let .penaltyAttempt(details):
        sawExplicitAttempts = true
        attempts += 1
        if details.result == .scored {
          scored += 1
        } else {
          missed += 1
        }
      default:
        continue
      }
    }

    if sawExplicitAttempts == false {
      for event in events {
        if case let .goal(details) = event.eventType, details.goalType == .penalty {
          attempts += 1
          scored += 1
        }
      }
    }

    return PenaltyStats(attempts: attempts, scored: scored, missed: missed)
  }

  private func averageAddedTime(in summaries: [PeriodSummary]) -> Int {
    guard summaries.isEmpty == false else { return 0 }
    let total = summaries.reduce(0) { $0 + max(0, $1.addedTimeSeconds) }
    let average = Double(total) / Double(summaries.count)
    return Int(average.rounded())
  }

  private func supabaseTeamSide(for team: TeamSide?) -> String? {
    guard let team else { return nil }
    switch team {
    case .home: return "home"
    case .away: return "away"
    }
  }

  private func domainTeamSide(from value: String?) -> TeamSide? {
    guard let value else { return nil }
    switch value.lowercased() {
    case "home": return .home
    case "away": return .away
    default: return nil
    }
  }

  private func supabaseEventType(for event: MatchEventRecord) -> String {
    switch event.eventType {
    case .goal:
      "goal"
    case let .card(details):
      switch details.cardType {
      case .yellow: "card_yellow"
      case .red:
        details.isSecondCautionDismissal ? "card_second_yellow" : "card_red"
      }
    case .substitution:
      "substitution"
    case .kickOff:
      "kick_off"
    case .periodStart:
      "period_start"
    case .halfTime:
      "half_time"
    case .periodEnd:
      "period_end"
    case .matchEnd:
      "match_end"
    case .penaltiesStart:
      "penalties_start"
    case .penaltyAttempt:
      "penalty_attempt"
    case .penaltiesEnd:
      "penalties_end"
    }
  }

  private func domainEventType(from supabaseType: String) -> MatchEventType? {
    switch supabaseType {
    case "goal":
      .goal(GoalDetails(goalType: .regular, playerNumber: nil, playerName: nil))
    case "penalty_attempt":
      .penaltyAttempt(PenaltyAttemptDetails(result: .missed, playerNumber: nil, round: 0))
    case "penalties_start":
      .penaltiesStart
    case "penalties_end":
      .penaltiesEnd
    case "kick_off":
      .kickOff
    case "period_start":
      .periodStart(1)
    case "period_end":
      .periodEnd(1)
    case "half_time":
      .halfTime
    case "match_end":
      .matchEnd
    case "card_yellow":
      .card(CardDetails(
        cardType: .yellow,
        recipientType: .player,
        playerNumber: nil,
        playerName: nil,
        officialRole: nil,
        reason: ""))
    case "card_red", "card_second_yellow":
      .card(CardDetails(
        cardType: .red,
        recipientType: .player,
        playerNumber: nil,
        playerName: nil,
        officialRole: nil,
        reason: supabaseType == "card_second_yellow" ? "R7 – Second Yellow" : "",
        reasonCode: supabaseType == "card_second_yellow" ? "R7" : nil,
        reasonTitle: supabaseType == "card_second_yellow" ? "Second Yellow" : nil))
    case "substitution":
      .substitution(SubstitutionDetails(playerOut: nil, playerIn: nil, playerOutName: nil, playerInName: nil))
    default:
      nil
    }
  }

  private func periodIndices(from events: [MatchEventRecord], match: Match) -> [Int] {
    let eventPeriods = Set(events.map(\.period))
    if eventPeriods.isEmpty {
      return Array(1...max(1, match.numberOfPeriods))
    }
    return Array(eventPeriods).sorted()
  }

  private func regulationSeconds(for period: Int, match: Match) -> Int {
    if period <= match.numberOfPeriods {
      let total = Int(match.duration)
      let periods = max(1, match.numberOfPeriods)
      return total / periods
    } else {
      return Int(match.extraTimeHalfLength)
    }
  }

  private func clockSeconds(for event: MatchEventRecord, match: Match) -> Int {
    guard let total = totalSeconds(from: event.matchTime) else { return 0 }
    let prior = self.priorRegulationSeconds(before: event.period, match: match)
    return max(0, total - prior)
  }

  private func priorRegulationSeconds(before period: Int, match: Match) -> Int {
    guard period > 1 else { return 0 }
    var total = 0
    for index in 1..<period {
      total += self.regulationSeconds(for: index, match: match)
    }
    return total
  }

  private func totalSeconds(from label: String) -> Int? {
    let components = label.split(separator: ":")
    guard components.count == 2,
          let minutes = Int(components[0]),
          let seconds = Int(components[1])
    else {
      return nil
    }
    return minutes * 60 + seconds
  }
}

extension TeamSide {
  fileprivate var opponent: TeamSide {
    switch self {
    case .home: .away
    case .away: .home
    }
  }
}
