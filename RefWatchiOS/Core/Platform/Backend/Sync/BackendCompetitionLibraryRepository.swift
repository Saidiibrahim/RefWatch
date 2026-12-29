import Combine
import Foundation
import RefWatchCore
import SwiftData

@MainActor
final class BackendCompetitionLibraryRepository: CompetitionLibraryStoring {
  private let store: SwiftDataCompetitionLibraryStore
  private let dateProvider: () -> Date
  private let sync: CollectionSyncQueue<CompetitionRecord>

  init(
    store: SwiftDataCompetitionLibraryStore,
    authStateProvider: AuthStateProviding,
    api: CompetitionRemoteServing,
    diagnosticsNotifications: NotificationCenter = .default,
    dateProvider: @escaping () -> Date = Date.init)
  {
    self.store = store
    self.dateProvider = dateProvider
    sync = CollectionSyncQueue(
      store: CollectionSyncStore(
        component: "competition_library", context: store.context,
        find: store.fetchCompetition(id:), publish: store.notifyChanges),
      auth: authStateProvider, notifications: diagnosticsNotifications, dateProvider: dateProvider)
    sync.start(
      upload: { record, owner in
        let request = CompetitionRemoteContract.CompetitionRequest(
          id: record.id, ownerId: owner,
          name: record.name, level: record.level)
        return try await api.syncCompetition(request).updatedAt
      },
      delete: { id in try await api.deleteCompetition(competitionId: id) },
      pull: { [weak self] owner, cursor in
        let rows = try await api.fetchCompetitions(ownerId: owner, updatedAfter: cursor)
        try self?.merge(rows, owner: owner)
      })
  }

  func refreshFromRemote() async throws {
    try await sync.refresh()
  }

  var changesPublisher: AnyPublisher<[CompetitionRecord], Never> { store.changesPublisher }

  func loadAll() throws -> [CompetitionRecord] { try store.loadAll() }
  func search(query: String) throws -> [CompetitionRecord] { try store.search(query: query) }

  func create(name: String, level: String?) throws -> CompetitionRecord {
    _ = try sync.requireOwner()
    let record = try sync.localChange { try store.create(name: name, level: level) }
    sync.didSave(record.id)
    return record
  }

  func update(_ record: CompetitionRecord) throws {
    try sync.check(record)
    try sync.localChange { try store.update(record) }
    sync.didSave(record.id)
  }

  func delete(_ record: CompetitionRecord) throws {
    try sync.check(record)
    try sync.delete([record.id])
  }

  func wipeAllForLogout() throws {
    try store.wipeAllForLogout()
  }

  private func merge(_ rows: [CompetitionRemoteContract.RemoteCompetition], owner: UUID) throws {
    try sync.merge(rows,
      insert: { remote in
        store.context.insert(CompetitionRecord(
          id: remote.id, name: remote.name, level: remote.level,
          ownerSupabaseId: owner.uuidString, lastModifiedAt: dateProvider(),
          remoteUpdatedAt: remote.updatedAt, needsRemoteSync: false))
      },
      update: { remote, record in
        record.name = remote.name
        record.level = remote.level
        record.remoteUpdatedAt = remote.updatedAt
        record.lastModifiedAt = dateProvider()
      })
  }
}

extension BackendCompetitionLibraryRepository: AggregateCompetitionApplying {
  func upsertCompetition(from aggregate: AggregateSnapshotPayload.Competition) throws {
    let owner = try sync.requireOwner()
    try sync.upsert(id: aggregate.id) {
      _ = try store.upsertFromAggregate(aggregate, ownerSupabaseId: owner.uuidString)
    }
  }

  func deleteCompetition(id: UUID) throws {
    try sync.delete([id])
  }
}
