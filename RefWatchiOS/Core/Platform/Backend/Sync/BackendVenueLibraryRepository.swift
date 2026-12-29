import Combine
import Foundation
import RefWatchCore
import SwiftData

@MainActor
final class BackendVenueLibraryRepository: VenueLibraryStoring {
  private let store: SwiftDataVenueLibraryStore
  private let dateProvider: () -> Date
  private let sync: CollectionSyncQueue<VenueRecord>

  init(
    store: SwiftDataVenueLibraryStore,
    authStateProvider: AuthStateProviding,
    api: VenueRemoteServing,
    diagnosticsNotifications: NotificationCenter = .default,
    dateProvider: @escaping () -> Date = Date.init)
  {
    self.store = store
    self.dateProvider = dateProvider
    sync = CollectionSyncQueue(
      store: CollectionSyncStore(
        component: "venue_library", context: store.context,
        find: store.fetchVenue(id:), publish: store.notifyChanges),
      auth: authStateProvider, notifications: diagnosticsNotifications, dateProvider: dateProvider)
    sync.start(
      upload: { record, owner in
        let request = VenueRemoteContract.VenueRequest(
          id: record.id, ownerId: owner,
          name: record.name, city: record.city, country: record.country, latitude: record.latitude, longitude: record.longitude)
        return try await api.syncVenue(request).updatedAt
      },
      delete: { id in try await api.deleteVenue(venueId: id) },
      pull: { [weak self] owner, cursor in
        let rows = try await api.fetchVenues(ownerId: owner, updatedAfter: cursor)
        try self?.merge(rows, owner: owner)
      })
  }

  func refreshFromRemote() async throws {
    try await sync.refresh()
  }

  var changesPublisher: AnyPublisher<[VenueRecord], Never> { store.changesPublisher }

  func loadAll() throws -> [VenueRecord] { try store.loadAll() }
  func search(query: String) throws -> [VenueRecord] { try store.search(query: query) }

  func create(name: String, city: String?, country: String?) throws -> VenueRecord {
    _ = try sync.requireOwner()
    let record = try sync.localChange { try store.create(name: name, city: city, country: country) }
    sync.didSave(record.id)
    return record
  }

  func update(_ record: VenueRecord) throws {
    try sync.check(record)
    try sync.localChange { try store.update(record) }
    sync.didSave(record.id)
  }

  func delete(_ record: VenueRecord) throws {
    try sync.check(record)
    try sync.delete([record.id])
  }

  func wipeAllForLogout() throws {
    try store.wipeAllForLogout()
  }

  private func merge(_ rows: [VenueRemoteContract.RemoteVenue], owner: UUID) throws {
    try sync.merge(rows,
      insert: { remote in
        store.context.insert(VenueRecord(
          id: remote.id, name: remote.name, city: remote.city, country: remote.country, latitude: remote.latitude, longitude: remote.longitude,
          ownerSupabaseId: owner.uuidString, lastModifiedAt: dateProvider(),
          remoteUpdatedAt: remote.updatedAt, needsRemoteSync: false))
      },
      update: { remote, record in
        record.name = remote.name
        record.city = remote.city
        record.country = remote.country
        record.latitude = remote.latitude
        record.longitude = remote.longitude
        record.remoteUpdatedAt = remote.updatedAt
        record.lastModifiedAt = dateProvider()
      })
  }
}

extension BackendVenueLibraryRepository: AggregateVenueApplying {
  func upsertVenue(from aggregate: AggregateSnapshotPayload.Venue) throws {
    let owner = try sync.requireOwner()
    try sync.upsert(id: aggregate.id) {
      _ = try store.upsertFromAggregate(aggregate, ownerSupabaseId: owner.uuidString)
    }
  }

  func deleteVenue(id: UUID) throws {
    try sync.delete([id])
  }
}
