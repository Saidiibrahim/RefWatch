import Foundation
import SwiftData

protocol CollectionSyncRecord: PersistentModel where ID == UUID {
  var ownerSupabaseId: String? { get }
  var needsRemoteSync: Bool { get set }
  var remoteUpdatedAt: Date? { get set }
  var lastModifiedAt: Date { get set }
}

extension TeamRecord: CollectionSyncRecord {}
extension ScheduledMatchRecord: CollectionSyncRecord {}
extension VenueRecord: CollectionSyncRecord {}
extension CompetitionRecord: CollectionSyncRecord {}

protocol CollectionRemoteRow {
  var id: UUID { get }
  var ownerId: UUID { get }
  var updatedAt: Date { get }
  var deletedAt: Date? { get }
}

extension TeamRemoteContract.RemoteTeam: CollectionRemoteRow {
  var id: UUID {
    team.id
  }

  var ownerId: UUID {
    team.ownerId
  }

  var updatedAt: Date {
    team.updatedAt
  }

  var deletedAt: Date? {
    team.deletedAt
  }
}

extension ScheduleRemoteContract.RemoteScheduledMatch: CollectionRemoteRow {}
extension VenueRemoteContract.RemoteVenue: CollectionRemoteRow {}
extension CompetitionRemoteContract.RemoteCompetition: CollectionRemoteRow {}

/// Each library has a dedicated context. No transaction here crosses an await.
@MainActor
final class CollectionSyncStore<Record: CollectionSyncRecord> {
  private let context: ModelContext
  let component: String
  let find: (UUID) throws -> Record?
  let publish: () -> Void
  private let persist: () throws -> Void
  private var cursor = BackendQuery.initialCollectionSyncFloor
  var updatedAfter: Date {
    BackendQuery.collectionPullCursor(from: self.cursor)
  }

  init(
    component: String,
    context: ModelContext,
    find: @escaping (UUID) throws -> Record?,
    publish: @escaping () -> Void,
    persist: (() throws -> Void)? = nil)
  {
    self.component = component
    self.context = context
    self.find = find
    self.publish = publish
    self.persist = persist ?? { try context.save() }
  }

  func pending(for owner: UUID) throws -> (deletes: Set<UUID>, uploads: Set<UUID>) {
    let deletes = try pendingDeletes()
    let records = try context.fetch(FetchDescriptor<Record>())
    let uploads = records.lazy.filter {
      $0.needsRemoteSync && $0.ownerSupabaseId.flatMap(UUID.init(uuidString:)) == owner
    }
    return (deletes, Set(uploads.map(\.id)).subtracting(deletes))
  }

  func delete(_ ids: Set<UUID>, owner: UUID) throws {
    try self.committing {
      for id in ids {
        if let existing = try find(id) {
          try self.requireOwner(existing, owner)
          self.context.delete(existing)
        }
        if try self.marker(for: id) == nil {
          self.context.insert(PendingCollectionDeletion(collection: self.component, rowID: id))
        }
      }
    }
  }

  /// The typed store saves its row synchronously. Remove any previous deletion
  /// before that save, so a restart never finds both a re-created row and a delete.
  func upsert(id: UUID, owner: UUID, save: () throws -> Void) throws {
    if let existing = try find(id) {
      try self.requireOwner(existing, owner)
    }
    try self.localChange {
      if let marker = try marker(for: id) {
        self.context.delete(marker)
      }
      try save()
    }
  }

  /// Typed stores publish after their own save. A failed operation must not be
  /// committed by a later receipt or merge on this same context.
  func localChange<Result>(_ save: () throws -> Result) throws -> Result {
    do {
      return try save()
    } catch {
      self.context.rollback()
      throw error
    }
  }

  func confirmDeletion(id: UUID) throws {
    guard let marker = try marker(for: id) else { return }
    try self.committing { self.context.delete(marker) }
  }

  func confirmUpload(_ record: Record, updatedAt: Date, now: Date) throws {
    if let previous = record.remoteUpdatedAt, updatedAt < previous {
      throw BackendAPIError.invalidResponse
    }
    try self.committing {
      record.remoteUpdatedAt = updatedAt
      record.needsRemoteSync = false
      record.lastModifiedAt = now
    }
    self.publish()
  }

  /// Only a committed pull moves the cursor. Keep skipped local intents inside
  /// the replay window until their own writes have been acknowledged.
  func merge<Row: CollectionRemoteRow>(
    _ rows: [Row],
    owner: UUID,
    insert: (Row) throws -> Void,
    update: (Row, Record) throws -> Void) throws
  {
    guard !rows.isEmpty else { return }
    guard rows.allSatisfy({ $0.ownerId == owner }), Set(rows.map(\.id)).count == rows.count else {
      throw BackendAPIError.invalidResponse
    }
    let deletions = try pendingDeletes()
    let existing = try context.fetch(FetchDescriptor<Record>())
    let byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
    var changed = false
    var firstDeferred: Date?
    var newest = self.cursor
    try self.committing {
      for row in rows {
        newest = max(newest, row.updatedAt)
        let local = byID[row.id]
        if let local {
          try self.requireOwner(local, owner)
        }
        if deletions.contains(row.id) || local?.needsRemoteSync == true {
          firstDeferred = min(firstDeferred ?? row.updatedAt, row.updatedAt)
          continue
        }
        if let local {
          guard BackendQuery.shouldApplyCollectionRow(updatedAt: row.updatedAt, over: local.remoteUpdatedAt)
          else { continue }
          if row.deletedAt != nil {
            self.context.delete(local)
          } else {
            try update(row, local)
          }
        } else {
          guard row.deletedAt == nil else { continue }
          try insert(row)
        }
        changed = true
      }
    }
    self.cursor = max(self.cursor, min(firstDeferred ?? newest, newest))
    if changed {
      self.publish()
    }
  }

  func requireOwner(_ record: Record, _ owner: UUID) throws {
    guard record.modelContext === self.context, record.ownerSupabaseId.flatMap(UUID.init(uuidString:)) == owner else {
      throw BackendAPIError.invalidRequest
    }
  }

  private func pendingDeletes() throws -> Set<UUID> {
    let collection = self.component
    let descriptor = FetchDescriptor<PendingCollectionDeletion>(
      predicate: #Predicate { $0.collection == collection })
    return try Set(self.context.fetch(descriptor).map(\.rowID))
  }

  private func marker(for id: UUID) throws -> PendingCollectionDeletion? {
    let key = PendingCollectionDeletion.key(collection: self.component, rowID: id)
    var descriptor = FetchDescriptor<PendingCollectionDeletion>(predicate: #Predicate { $0.key == key })
    descriptor.fetchLimit = 1
    return try self.context.fetch(descriptor).first
  }

  private func committing(_ mutate: () throws -> Void) throws {
    try self.localChange {
      try mutate()
      if self.context.hasChanges {
        try self.persist()
      }
    }
  }
}
