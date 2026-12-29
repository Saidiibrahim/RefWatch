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
    self.sync = CollectionSyncQueue(
      store: CollectionSyncStore(
        component: "competition_library",
        context: store.context,
        find: store.fetchCompetition(id:),
        publish: store.notifyChanges),
      auth: authStateProvider,
      notifications: diagnosticsNotifications,
      dateProvider: dateProvider)
    self.sync.start(
      upload: { record, owner in
        let request = CompetitionRemoteContract.CompetitionRequest(
          id: record.id,
          ownerId: owner,
          name: record.name,
          level: record.level)
        return try await api.syncCompetition(request).updatedAt
      },
      delete: { id in try await api.deleteCompetition(competitionId: id) },
      pull: { [weak self] owner, cursor in
        let rows = try await api.fetchCompetitions(ownerId: owner, updatedAfter: cursor)
        try self?.merge(rows, owner: owner)
      })
  }

  func refreshFromRemote() async throws {
    try await self.sync.refresh()
  }

  var changesPublisher: AnyPublisher<[CompetitionRecord], Never> {
    self.store.changesPublisher
  }

  func loadAll() throws -> [CompetitionRecord] {
    try self.store.loadAll()
  }

  func search(query: String) throws -> [CompetitionRecord] {
    try self.store.search(query: query)
  }

  func create(name: String, level: String?) throws -> CompetitionRecord {
    _ = try self.sync.requireOwner()
    let record = try sync.localChange { try self.store.create(name: name, level: level) }
    self.sync.didSave(record.id)
    return record
  }

  func update(_ record: CompetitionRecord) throws {
    try self.sync.check(record)
    try self.sync.localChange { try self.store.update(record) }
    self.sync.didSave(record.id)
  }

  func delete(_ record: CompetitionRecord) throws {
    try self.sync.check(record)
    try self.sync.delete([record.id])
  }

  func wipeAllForLogout() throws {
    try self.store.wipeAllForLogout()
  }

  private func merge(_ rows: [CompetitionRemoteContract.RemoteCompetition], owner: UUID) throws {
    try self.sync.merge(
      rows,
      insert: { remote in
        self.store.context.insert(CompetitionRecord(
          id: remote.id,
          name: remote.name,
          level: remote.level,
          ownerSupabaseId: owner.uuidString,
          lastModifiedAt: self.dateProvider(),
          remoteUpdatedAt: remote.updatedAt,
          needsRemoteSync: false))
      },
      update: { remote, record in
        record.name = remote.name
        record.level = remote.level
        record.remoteUpdatedAt = remote.updatedAt
        record.lastModifiedAt = self.dateProvider()
      })
  }
}

extension BackendCompetitionLibraryRepository: AggregateCompetitionApplying {
  func upsertCompetition(from aggregate: AggregateSnapshotPayload.Competition) throws {
    let owner = try sync.requireOwner()
    try self.sync.upsert(id: aggregate.id) {
      _ = try self.store.upsertFromAggregate(aggregate, ownerSupabaseId: owner.uuidString)
    }
  }

  func deleteCompetition(id: UUID) throws {
    try self.sync.delete([id])
  }
}
