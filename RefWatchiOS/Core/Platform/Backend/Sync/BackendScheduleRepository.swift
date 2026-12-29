import Combine
import Foundation
import RefWatchCore
import SwiftData

@MainActor
final class BackendScheduleRepository: ScheduleStoring {
  private let store: SwiftDataScheduleStore
  private let dateProvider: () -> Date
  private let sync: CollectionSyncQueue<ScheduledMatchRecord>

  init(
    store: SwiftDataScheduleStore,
    authStateProvider: AuthStateProviding,
    api: ScheduleRemoteServing,
    diagnosticsNotifications: NotificationCenter = .default,
    dateProvider: @escaping () -> Date = Date.init,
    pullInterval: TimeInterval = 300)
  {
    self.store = store
    self.dateProvider = dateProvider
    sync = CollectionSyncQueue(
      store: CollectionSyncStore(
        component: "schedule",
        context: store.context,
        find: store.record(id:),
        publish: store.publishSnapshot),
      auth: authStateProvider,
      notifications: diagnosticsNotifications,
      dateProvider: dateProvider)
    sync.start(
      pullInterval: pullInterval,
      upload: { [weak self] record, owner in
        guard let self else { throw CancellationError() }
        let request = self.makeUpsertRequest(for: record, ownerUUID: owner)
        return try await api.syncScheduledMatch(request).updatedAt
      },
      delete: { id in try await api.deleteScheduledMatch(id: id) },
      pull: { [weak self] owner, cursor in
        let rows = try await api.fetchScheduledMatches(ownerId: owner, updatedAfter: cursor)
        try self?.merge(rows, owner: owner)
      })
  }

  func refreshFromRemote() async throws {
    try await sync.refresh()
  }

  var changesPublisher: AnyPublisher<[ScheduledMatch], Never> { store.changesPublisher }

  func loadAll() -> [ScheduledMatch] { store.loadAll() }

  func save(_ item: ScheduledMatch) throws {
    let owner = try sync.requireOwner()
    if let claimed = item.ownerSupabaseId, UUID(uuidString: claimed) != owner {
      throw BackendAPIError.invalidRequest
    }
    var updated = item
    updated.ownerSupabaseId = owner.uuidString
    updated.needsRemoteSync = true
    try sync.upsert(id: item.id) { try store.save(updated) }
  }

  func delete(id: UUID) throws {
    try sync.delete([id])
  }

  func wipeAll() throws {
    _ = try sync.requireOwner()
    let rows = try store.context.fetch(FetchDescriptor<ScheduledMatchRecord>())
    try sync.delete(Set(rows.map(\.id)))
  }

  private func merge(_ rows: [ScheduleRemoteContract.RemoteScheduledMatch], owner: UUID) throws {
    try sync.merge(
      rows,
      insert: { try insertRemoteMatch($0, ownerUUID: owner) },
      update: { apply(remote: $0, to: $1, ownerUUID: owner) })
  }

  private func insertRemoteMatch(_ remote: ScheduleRemoteContract.RemoteScheduledMatch, ownerUUID: UUID) throws {
    let record = ScheduledMatchRecord(
      id: remote.id,
      kickoff: remote.kickoffAt,
      homeName: remote.homeTeamName,
      awayName: remote.awayTeamName,
      homeTeamId: remote.homeTeamId,
      awayTeamId: remote.awayTeamId,
      homeMatchSheet: remote.homeMatchSheet,
      awayMatchSheet: remote.awayMatchSheet,
      competition: remote.competitionName,
      notes: remote.notes,
      status: remote.status,
      ownerSupabaseId: ownerUUID.uuidString,
      lastModifiedAt: self.dateProvider(),
      remoteUpdatedAt: remote.updatedAt,
      needsRemoteSync: false,
      sourceDeviceId: remote.sourceDeviceId)
    self.store.context.insert(record)
  }

  private func apply(
    remote: ScheduleRemoteContract.RemoteScheduledMatch,
    to record: ScheduledMatchRecord,
    ownerUUID: UUID)
  {
    record.homeName = remote.homeTeamName
    record.awayName = remote.awayTeamName
    record.homeTeamId = remote.homeTeamId
    record.awayTeamId = remote.awayTeamId
    record.homeMatchSheet = remote.homeMatchSheet
    record.awayMatchSheet = remote.awayMatchSheet
    record.kickoff = remote.kickoffAt
    record.competition = remote.competitionName
    record.notes = remote.notes
    record.status = remote.status
    record.sourceDeviceId = remote.sourceDeviceId
    record.applyRemoteSyncMetadata(
      ownerId: ownerUUID.uuidString,
      remoteUpdatedAt: remote.updatedAt,
      status: remote.status,
      synchronizedAt: self.dateProvider())
  }

  private func makeUpsertRequest(for record: ScheduledMatchRecord, ownerUUID: UUID) -> ScheduleRemoteContract
  .UpsertRequest {
    ScheduleRemoteContract.UpsertRequest(
      id: record.id,
      ownerId: ownerUUID,
      homeTeamName: record.homeName,
      awayTeamName: record.awayName,
      kickoffAt: record.kickoff,
      status: record.status,
      competitionId: nil,
      competitionName: record.competition,
      venueId: nil,
      venueName: nil,
      homeTeamId: record.homeTeamId ?? record.homeTeam?.id,
      awayTeamId: record.awayTeamId ?? record.awayTeam?.id,
      homeMatchSheet: record.homeMatchSheet,
      awayMatchSheet: record.awayMatchSheet,
      notes: record.notes,
      sourceDeviceId: record.sourceDeviceId)
  }
}

extension BackendScheduleRepository: AggregateScheduleApplying {
  func upsertSchedule(from aggregate: AggregateSnapshotPayload.Schedule) throws {
    let owner = try sync.requireOwner()
    try sync.upsert(id: aggregate.id) {
      _ = try store.upsertFromAggregate(aggregate, ownerSupabaseId: owner.uuidString)
    }
  }

  func deleteSchedule(id: UUID) throws {
    try sync.delete([id])
  }
}
