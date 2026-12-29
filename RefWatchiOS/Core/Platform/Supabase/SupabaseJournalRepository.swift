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
  private let log = AppLog.supabase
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
    dateProvider: @escaping () -> Date = Date.init
  ) {
    self.api = api
    self.authStateProvider = authStateProvider
    self.dateProvider = dateProvider
    authCancellable = authStateProvider.statePublisher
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
    return entries.values.filter { $0.matchId == matchId }.sorted { $0.updatedAt > $1.updatedAt }
  }

  func loadLatest(for matchId: UUID) async throws -> JournalEntry? {
    try await loadEntries(for: matchId).first
  }

  func loadRecent(limit: Int) async throws -> [JournalEntry] {
    refreshOwner()
    triggerPull()
    return Array(entries.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(max(1, limit)))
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
    toImprove: String?
  ) async throws -> JournalEntry {
    let owner = try requireOwner(operation: "create journal entry")
    let generation = accountGeneration
    if let pullTask { await pullTask.value }
    try checkAccount(owner, generation)
    let now = dateProvider()
    // There is one assessment identity per match, including a deleted assessment.
    let deleted = tombstones.values.first { $0.matchId == matchId }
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
    let generation = accountGeneration
    let mutation = mutationGeneration
    try await api.deleteAssessment(id: id)
    try checkAccount(owner, generation)
    let mayApply = mutation == mutationGeneration
    mutationGeneration = UUID()
    if mayApply, let removed = entries.removeValue(forKey: id) {
      // Keep the ID and last known version while the authoritative tombstone is in flight.
      tombstones[id] = .init(id: id, matchId: removed.matchId,
        createdAt: removed.createdAt, updatedAt: removed.updatedAt, confirmed: false)
      publishChange()
    }
    triggerPull(afterMutation: true)
  }

  func deleteAll(for matchId: UUID) async throws {
    _ = try requireOwner(operation: "delete journal entries")
    let ids = entries.values.filter { $0.matchId == matchId }.map(\.id)
    for id in ids { try await delete(id: id) }
  }

  func wipeAllForLogout() async throws {
    resetCache()
    publishChange()
  }
}

private extension BackendJournalRepository {
  var currentOwner: UUID? {
    authStateProvider.currentUserId.flatMap(UUID.init(uuidString:))
  }

  func refreshOwner() {
    let owner = currentOwner
    guard ownerUUID != owner else { return }
    ownerUUID = owner
    resetCache()
    publishChange()
    triggerPull()
  }

  func resetCache() {
    accountGeneration = UUID()
    mutationGeneration = UUID()
    cursor = BackendQuery.initialCollectionSyncFloor
    pullTask?.cancel()
    pullTask = nil
    refreshAfterPull = false
    entries.removeAll()
    tombstones.removeAll()
  }

  func requireOwner(operation: String) throws -> UUID {
    refreshOwner()
    guard let ownerUUID else { throw PersistenceAuthError.signedOut(operation: operation) }
    return ownerUUID
  }

  func checkAccount(_ owner: UUID, _ generation: UUID) throws {
    try Task.checkCancellation()
    guard owner == currentOwner, owner == ownerUUID, generation == accountGeneration else {
      throw BackendAPIError.unauthenticated(message: "Your RefWatch account changed.")
    }
  }

  private func confirmedDeletionVersion(_ deleted: DeletedAssessment?, owner: UUID, generation: UUID) async throws -> Date? {
    guard let deleted else { return nil }
    if deleted.confirmed { return deleted.updatedAt }
    let mutation = mutationGeneration
    let rows = try await api.fetchAssessments(ownerId: owner, updatedAfter: deleted.updatedAt)
    try checkAccount(owner, generation)
    guard mutation == mutationGeneration else { throw assessmentConflict() }
    guard rows.allSatisfy({ $0.ownerId == owner }) else { throw BackendAPIError.invalidResponse }
    guard let row = rows.first(where: { $0.id == deleted.id }) else { return nil }
    guard row.matchId == deleted.matchId, row.deletedAt != nil else { throw assessmentConflict() }
    return row.updatedAt
  }

  func send(_ entry: JournalEntry, owner: UUID, base: Date?) async throws -> JournalEntry {
    let generation = accountGeneration
    try checkAccount(owner, generation)
    let mutation = mutationGeneration
    let request = JournalRemoteContract.AssessmentRequest(
      id: entry.id, matchId: entry.matchId, ownerId: owner, rating: entry.rating,
      overall: entry.overall, wentWell: entry.wentWell, toImprove: entry.toImprove,
      createdAt: entry.createdAt, baseUpdatedAt: base.map(Self.versionFormatter.string(from:)))
    let result: JournalRemoteContract.SyncResult
    do {
      result = try await api.syncAssessment(request)
    } catch BackendAPIError.validation(message: "assessment_conflict", details: _) {
      triggerPull()
      throw assessmentConflict()
    }
    try checkAccount(owner, generation)
    var saved = entry
    saved.updatedAt = result.updatedAt
    let mayApply = mutation == mutationGeneration
    mutationGeneration = UUID()
    if mayApply && shouldApply(saved.updatedAt, id: saved.id) {
      entries[saved.id] = saved
      tombstones.removeValue(forKey: saved.id)
      publishChange()
    }
    triggerPull(afterMutation: true)
    return saved
  }

  func triggerPull(afterMutation: Bool = false) {
    guard let owner = ownerUUID else { return }
    if pullTask != nil {
      if afterMutation { refreshAfterPull = true }
      return
    }
    let account = accountGeneration
    let mutation = mutationGeneration
    pullTask = Task { [weak self] in
      await self?.pull(owner: owner, account: account, mutation: mutation)
    }
  }

  func pull(owner: UUID, account: UUID, mutation: UUID) async {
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
      try checkAccount(owner, account)
      let remote = try await api.fetchAssessments(
        ownerId: owner, updatedAfter: BackendQuery.collectionPullCursor(from: cursor))
      try checkAccount(owner, account)
      // Discard a snapshot started before a local mutation acknowledgement.
      guard mutation == mutationGeneration else { return }
      guard remote.allSatisfy({ $0.ownerId == owner }) else { throw BackendAPIError.invalidResponse }
      apply(remote)
    } catch {
      if account == accountGeneration && !Task.isCancelled {
        log.error("Journal pull failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func shouldApply(_ version: Date, id: UUID) -> Bool {
    BackendQuery.shouldApplyCollectionRow(updatedAt: version,
      over: entries[id]?.updatedAt ?? tombstones[id]?.updatedAt)
  }

  func apply(_ remote: [JournalRemoteContract.RemoteAssessment]) {
    var changed = false
    for row in remote where shouldApply(row.updatedAt, id: row.id) {
      if row.deletedAt != nil {
        if entries.removeValue(forKey: row.id) != nil { changed = true }
        tombstones[row.id] = .init(id: row.id, matchId: row.matchId,
          createdAt: row.createdAt, updatedAt: row.updatedAt, confirmed: true)
      } else {
        entries[row.id] = JournalEntry(
          id: row.id, matchId: row.matchId, createdAt: row.createdAt, updatedAt: row.updatedAt,
          ownerId: row.ownerId.uuidString, rating: row.rating, overall: row.overall,
          wentWell: row.wentWell, toImprove: row.toImprove)
        tombstones.removeValue(forKey: row.id)
        changed = true
      }
    }
    if let newest = remote.map(\.updatedAt).max() {
      cursor = max(cursor ?? newest, newest)
    }
    if changed { publishChange() }
  }

  func publishChange() {
    NotificationCenter.default.post(name: .journalDidChange, object: nil)
  }

  func assessmentConflict() -> BackendAPIError {
    .validation(message: "This assessment changed on another device. Reopen the assessment before saving again.", details: nil)
  }
}
