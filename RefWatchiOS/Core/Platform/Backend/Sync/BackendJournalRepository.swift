import Combine
import Foundation
import OSLog
import RefWatchCore

/// Online-first assessment writes and an account-scoped in-memory read cache.
@MainActor
final class BackendJournalRepository: JournalEntryStoring {
  private struct DeletedAssessment {
    let id: UUID
    let matchId: UUID
    let createdAt: Date
    let updatedAt: Date
    let confirmed: Bool
  }

  private let api: JournalRemoteServing
  private let authStateProvider: AuthStateProviding
  private let dateProvider: () -> Date
  private let log = AppLog.backend
  private static let versionFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private var authCancellable: AnyCancellable?
  private var ownerUUID: UUID?
  private var accountGeneration = UUID()
  private var mutationGeneration = UUID()
  private var pullTask: Task<Void, Never>?
  private var refreshAfterPull = false
  private var cursor: Date? = BackendQuery.initialCollectionSyncFloor
  private var entries: [UUID: JournalEntry] = [:]
  private var tombstones: [UUID: DeletedAssessment] = [:]

  init(
    authStateProvider: AuthStateProviding,
    api: JournalRemoteServing,
    dateProvider: @escaping () -> Date = Date.init)
  {
    self.api = api
    self.authStateProvider = authStateProvider
    self.dateProvider = dateProvider
    self.authCancellable = authStateProvider.statePublisher
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in Task { @MainActor in self?.refreshOwner() } }
    refreshOwner()
  }

  deinit {
    authCancellable?.cancel()
    pullTask?.cancel()
  }

  func loadEntries(for matchId: UUID) async throws -> [JournalEntry] {
    refreshOwner()
    triggerPull()
    return self.entries.values.filter { $0.matchId == matchId }.sorted { $0.updatedAt > $1.updatedAt }
  }

  func loadLatest(for matchId: UUID) async throws -> JournalEntry? {
    try await self.loadEntries(for: matchId).first
  }

  func loadRecent(limit: Int) async throws -> [JournalEntry] {
    refreshOwner()
    triggerPull()
    return Array(self.entries.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(max(1, limit)))
  }

  func upsert(_ entry: JournalEntry) async throws {
    let owner = try requireOwner(operation: "save journal entry")
    if let entryOwner = entry.ownerId, UUID(uuidString: entryOwner) != owner {
      throw BackendAPIError.forbidden(message: "This assessment belongs to a different RefWatch account.")
    }
    var owned = entry
    owned.ownerId = owner.uuidString
    _ = try await send(owned, owner: owner, base: entry.updatedAt)
  }

  func create(
    matchId: UUID,
    rating: Int?,
    overall: String?,
    wentWell: String?,
    toImprove: String?) async throws -> JournalEntry
  {
    let owner = try requireOwner(operation: "create journal entry")
    let generation = self.accountGeneration
    if let pullTask {
      await pullTask.value
    }
    try checkAccount(owner, generation)
    let now = self.dateProvider()
    // There is one assessment identity per match, including a deleted assessment.
    let deleted = self.tombstones.values.first { $0.matchId == matchId }
    let entry = JournalEntry(
      id: deleted?.id ?? UUID(),
      matchId: matchId,
      createdAt: deleted?.createdAt ?? now,
      updatedAt: now,
      ownerId: owner.uuidString,
      rating: rating,
      overall: overall,
      wentWell: wentWell,
      toImprove: toImprove)
    let base = try await confirmedDeletionVersion(deleted, owner: owner, generation: generation)
    try checkAccount(owner, generation)
    return try await send(entry, owner: owner, base: base)
  }

  func delete(id: UUID) async throws {
    let owner = try requireOwner(operation: "delete journal entry")
    let generation = self.accountGeneration
    let mutation = self.mutationGeneration
    try await self.api.deleteAssessment(id: id)
    try checkAccount(owner, generation)
    let mayApply = mutation == self.mutationGeneration
    self.mutationGeneration = UUID()
    if mayApply, let removed = entries.removeValue(forKey: id) {
      // Keep the ID and last known version while the authoritative tombstone is in flight.
      self.tombstones[id] = .init(
        id: id,
        matchId: removed.matchId,
        createdAt: removed.createdAt,
        updatedAt: removed.updatedAt,
        confirmed: false)
      publishChange()
    }
    triggerPull(afterMutation: true)
  }

  func deleteAll(for matchId: UUID) async throws {
    _ = try requireOwner(operation: "delete journal entries")
    let ids = self.entries.values.filter { $0.matchId == matchId }.map(\.id)
    for id in ids {
      try await self.delete(id: id)
    }
  }

  func wipeAllForLogout() async throws {
    resetCache()
    publishChange()
  }
}

extension BackendJournalRepository {
  private var currentOwner: UUID? {
    self.authStateProvider.currentUserId.flatMap(UUID.init(uuidString:))
  }

  private func refreshOwner() {
    let owner = self.currentOwner
    guard self.ownerUUID != owner else { return }
    self.ownerUUID = owner
    self.resetCache()
    self.publishChange()
    self.triggerPull()
  }

  private func resetCache() {
    self.accountGeneration = UUID()
    self.mutationGeneration = UUID()
    self.cursor = BackendQuery.initialCollectionSyncFloor
    self.pullTask?.cancel()
    self.pullTask = nil
    self.refreshAfterPull = false
    self.entries.removeAll()
    self.tombstones.removeAll()
  }

  private func requireOwner(operation: String) throws -> UUID {
    self.refreshOwner()
    guard let ownerUUID else { throw PersistenceAuthError.signedOut(operation: operation) }
    return ownerUUID
  }

  private func checkAccount(_ owner: UUID, _ generation: UUID) throws {
    try Task.checkCancellation()
    guard owner == self.currentOwner, owner == self.ownerUUID, generation == self.accountGeneration else {
      throw BackendAPIError.unauthenticated(message: "Your RefWatch account changed.")
    }
  }

  private func confirmedDeletionVersion(
    _ deleted: DeletedAssessment?,
    owner: UUID,
    generation: UUID) async throws -> Date?
  {
    guard let deleted else { return nil }
    if deleted.confirmed {
      return deleted.updatedAt
    }
    let mutation = self.mutationGeneration
    let rows = try await api.fetchAssessments(ownerId: owner, updatedAfter: deleted.updatedAt)
    try self.checkAccount(owner, generation)
    guard mutation == self.mutationGeneration else { throw self.assessmentConflict() }
    guard rows.allSatisfy({ $0.ownerId == owner }) else { throw BackendAPIError.invalidResponse }
    guard let row = rows.first(where: { $0.id == deleted.id }) else { return nil }
    guard row.matchId == deleted.matchId, row.deletedAt != nil else { throw self.assessmentConflict() }
    return row.updatedAt
  }

  private func send(_ entry: JournalEntry, owner: UUID, base: Date?) async throws -> JournalEntry {
    let generation = self.accountGeneration
    try self.checkAccount(owner, generation)
    let mutation = self.mutationGeneration
    let request = JournalRemoteContract.AssessmentRequest(
      id: entry.id,
      matchId: entry.matchId,
      ownerId: owner,
      rating: entry.rating,
      overall: entry.overall,
      wentWell: entry.wentWell,
      toImprove: entry.toImprove,
      createdAt: entry.createdAt,
      baseUpdatedAt: base.map(Self.versionFormatter.string(from:)))
    let result: JournalRemoteContract.SyncResult
    do {
      result = try await self.api.syncAssessment(request)
    } catch BackendAPIError.validation(message: "assessment_conflict", details: _) {
      self.triggerPull()
      throw self.assessmentConflict()
    }
    try self.checkAccount(owner, generation)
    var saved = entry
    saved.updatedAt = result.updatedAt
    let mayApply = mutation == self.mutationGeneration
    self.mutationGeneration = UUID()
    if mayApply, self.shouldApply(saved.updatedAt, id: saved.id) {
      self.entries[saved.id] = saved
      self.tombstones.removeValue(forKey: saved.id)
      self.publishChange()
    }
    self.triggerPull(afterMutation: true)
    return saved
  }

  private func triggerPull(afterMutation: Bool = false) {
    guard let owner = ownerUUID else { return }
    if self.pullTask != nil {
      if afterMutation {
        self.refreshAfterPull = true
      }
      return
    }
    let account = self.accountGeneration
    let mutation = self.mutationGeneration
    self.pullTask = Task { [weak self] in
      await self?.pull(owner: owner, account: account, mutation: mutation)
    }
  }

  private func pull(owner: UUID, account: UUID, mutation: UUID) async {
    defer {
      if account == accountGeneration {
        pullTask = nil
        if refreshAfterPull {
          refreshAfterPull = false
          triggerPull()
        }
      }
    }

    do {
      try self.checkAccount(owner, account)
      let remote = try await api.fetchAssessments(
        ownerId: owner, updatedAfter: BackendQuery.collectionPullCursor(from: self.cursor))
      try self.checkAccount(owner, account)
      // Discard a snapshot started before a local mutation acknowledgement.
      guard mutation == self.mutationGeneration else { return }
      guard remote.allSatisfy({ $0.ownerId == owner }) else { throw BackendAPIError.invalidResponse }
      self.apply(remote)
    } catch {
      if account == self.accountGeneration, !Task.isCancelled {
        self.log.error("Journal pull failed")
      }
    }
  }

  private func shouldApply(_ version: Date, id: UUID) -> Bool {
    BackendQuery.shouldApplyCollectionRow(
      updatedAt: version,
      over: self.entries[id]?.updatedAt ?? self.tombstones[id]?.updatedAt)
  }

  private func apply(_ remote: [JournalRemoteContract.RemoteAssessment]) {
    var changed = false
    for row in remote where self.shouldApply(row.updatedAt, id: row.id) {
      if row.deletedAt != nil {
        if entries.removeValue(forKey: row.id) != nil {
          changed = true
        }
        tombstones[row.id] = .init(
          id: row.id,
          matchId: row.matchId,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          confirmed: true)
      } else {
        entries[row.id] = JournalEntry(
          id: row.id,
          matchId: row.matchId,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          ownerId: row.ownerId.uuidString,
          rating: row.rating,
          overall: row.overall,
          wentWell: row.wentWell,
          toImprove: row.toImprove)
        tombstones.removeValue(forKey: row.id)
        changed = true
      }
    }
    if let newest = remote.map(\.updatedAt).max() {
      self.cursor = max(self.cursor ?? newest, newest)
    }
    if changed {
      self.publishChange()
    }
  }

  private func publishChange() {
    NotificationCenter.default.post(name: .journalDidChange, object: nil)
  }

  private func assessmentConflict() -> BackendAPIError {
    .validation(
      message: "This assessment changed on another device. Reopen the assessment before saving again.",
      details: nil)
  }
}
