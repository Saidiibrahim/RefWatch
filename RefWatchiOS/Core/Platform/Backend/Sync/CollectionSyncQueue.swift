import Combine
import Foundation
import OSLog
import RefWatchCore

/// One account and one collection per queue. SwiftData holds durable intent.
/// A fresh ticket makes an in-flight receipt harmless after another local edit.
@MainActor
final class CollectionSyncQueue<Record: CollectionSyncRecord> {
  private enum Kind { case upload, delete }

  private struct Entry {
    let id: UUID
    let kind: Kind
    let ticket = UUID()
    var failures = 0
    var readyAt: Date? = .distantPast
  }

  private let store: CollectionSyncStore<Record>
  private let auth: AuthStateProviding
  private let notifications: NotificationCenter
  private let now: () -> Date
  private let dateProvider: () -> Date
  private var boundOwner: UUID?
  private var subscription: AnyCancellable?
  private var entries: [UUID: Entry] = [:]
  private var pump: Task<Void, Never>?
  private var wake: Task<Void, Never>?
  private var refreshTask: Task<Void, Error>?
  private var periodic: Task<Void, Never>?
  private var upload: ((Record, UUID) async throws -> Date)?
  private var deleteRemote: ((UUID) async throws -> Void)?
  private var pull: ((UUID, Date) async throws -> Void)?

  init(
    store: CollectionSyncStore<Record>,
    auth: AuthStateProviding,
    notifications: NotificationCenter,
    dateProvider: @escaping () -> Date,
    now: @escaping () -> Date = Date.init)
  {
    self.store = store
    self.auth = auth
    self.notifications = notifications
    self.dateProvider = dateProvider
    self.now = now
    self.boundOwner = auth.currentUserId.flatMap(UUID.init(uuidString:))
    self.subscription = auth.statePublisher.sink { [weak self] state in
      guard let self else { return }
      guard case let .signedIn(id, _, _) = state,
            let owner = self.boundOwner, UUID(uuidString: id) == owner
      else {
        self.invalidate()
        return
      }
    }
  }

  deinit {
    periodic?.cancel()
    refreshTask?.cancel()
    wake?.cancel()
    pump?.cancel()
  }

  func start(
    pullInterval: TimeInterval? = nil,
    upload: @escaping (Record, UUID) async throws -> Date,
    delete: @escaping (UUID) async throws -> Void,
    pull: @escaping (UUID, Date) async throws -> Void)
  {
    self.upload = upload
    self.deleteRemote = delete
    self.pull = pull
    guard self.ownerID != nil else { return }
    Task { [weak self] in await self?.refreshInBackground() }
    guard let pullInterval, pullInterval > 0 else { return }
    self.periodic = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(pullInterval)) } catch { return }
        guard let self, self.ownerID != nil else { return }
        await self.refreshInBackground()
      }
    }
  }

  private var ownerID: UUID? {
    guard let boundOwner, auth.currentUserId.flatMap(UUID.init(uuidString:)) == boundOwner else { return nil }
    return boundOwner
  }

  func requireOwner() throws -> UUID {
    guard let ownerID else { throw PersistenceAuthError.signedOut(operation: "sync library changes") }
    return ownerID
  }

  func localChange<Result>(_ save: () throws -> Result) throws -> Result {
    _ = try self.requireOwner()
    return try self.store.localChange(save)
  }

  func check(_ record: Record) throws {
    try self.store.requireOwner(record, self.requireOwner())
  }

  func delete(_ ids: Set<UUID>) throws {
    guard !ids.isEmpty else { return }
    try self.store.delete(ids, owner: self.requireOwner())
    for id in ids {
      self.entries[id] = Entry(id: id, kind: .delete)
    }
    self.schedule()
    self.store.publish()
  }

  func upsert(id: UUID, save: () throws -> Void) throws {
    try self.store.upsert(id: id, owner: self.requireOwner(), save: save)
    self.didSave(id)
  }

  func didSave(_ id: UUID) {
    guard self.ownerID != nil else { return }
    self.entries[id] = Entry(id: id, kind: .upload)
    self.schedule()
  }

  func merge<Row: CollectionRemoteRow>(
    _ rows: [Row],
    insert: (Row) throws -> Void,
    update: (Row, Record) throws -> Void) throws
  {
    try Task.checkCancellation()
    try self.store.merge(rows, owner: self.requireOwner(), insert: insert, update: update)
  }

  func refresh(retryBlocked: Bool = true) async throws {
    if let refreshTask {
      return try await refreshTask.value
    }
    let owner = try requireOwner()
    let task = Task { @MainActor [weak self] in
      guard let self else { throw CancellationError() }
      defer {
        self.refreshTask = nil
        self.schedule()
      }
      await self.pump?.value
      try Task.checkCancellation()
      guard self.ownerID == owner, let pull = self.pull else { throw CancellationError() }
      let pending = try self.store.pending(for: owner)
      for id in pending.deletes where self.entries[id] == nil {
        self.entries[id] = Entry(id: id, kind: .delete)
      }
      for id in pending.uploads where self.entries[id] == nil {
        self.entries[id] = Entry(id: id, kind: .upload)
      }
      if retryBlocked {
        for id in self.entries.keys where self.entries[id]?.readyAt == nil {
          self.entries[id]?.readyAt = .distantPast
        }
      }
      await self.process(self.readyBatch())
      try Task.checkCancellation()
      guard self.ownerID == owner else { throw CancellationError() }
      try await pull(owner, self.store.updatedAfter)
    }
    refreshTask = task
    try await task.value
  }

  private func refreshInBackground() async {
    do {
      try await self.refresh(retryBlocked: false)
    } catch {
      if self.ownerID != nil {
        AppLog.backend.error("Library refresh unavailable")
      }
    }
  }

  private func invalidate() {
    guard self.boundOwner != nil else { return }
    self.boundOwner = nil
    self.refreshTask?.cancel()
    self.periodic?.cancel()
    self.pump?.cancel()
    self.wake?.cancel()
    self.entries.removeAll()
    self.publishStatus()
  }

  private func readyBatch() -> [Entry] {
    let instant = self.now()
    return self.entries.values.filter { ($0.readyAt ?? .distantFuture) <= instant }.sorted {
      if $0.kind != $1.kind {
        return $0.kind == .delete
      }
      return $0.id < $1.id
    }
  }

  private func schedule() {
    self.wake?.cancel()
    self.wake = nil
    self.publishStatus()
    guard self.ownerID != nil, self.pump == nil, self.refreshTask == nil, !self.entries.isEmpty else { return }
    let batch = self.readyBatch()
    if batch.isEmpty {
      guard let next = entries.values.compactMap(\.readyAt).min() else { return }
      let delay = max(0, next.timeIntervalSince(self.now()))
      self.wake = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        guard !Task.isCancelled else { return }
        self?.schedule()
      }
      return
    }
    self.pump = Task { [weak self] in
      guard let self else { return }
      await self.process(batch)
      self.pump = nil
      self.schedule()
    }
  }

  /// Never drain a retry back into the same batch. Other rows and the pull
  /// get a turn even if an individual request fails indefinitely.
  private func process(_ batch: [Entry]) async {
    guard let owner = ownerID, let upload, let deleteRemote else { return }
    for entry in batch {
      guard self.ownerID == owner, !Task.isCancelled else { return }
      guard self.isCurrent(entry) else { continue }
      do {
        switch entry.kind {
        case .delete:
          do {
            try await deleteRemote(entry.id)
          } catch BackendAPIError.server(status: 404, message: "not_found") {
            // Idempotent retry after the previous response was lost.
          }
          guard self.isCurrent(entry) else { continue }
          try self.store.confirmDeletion(id: entry.id)
        case .upload:
          if let record = try store.find(entry.id), record.needsRemoteSync {
            try self.store.requireOwner(record, owner)
            let editedAt = record.lastModifiedAt
            let received = try await upload(record, owner)
            guard self.isCurrent(entry) else { continue }
            if let latest = try store.find(entry.id), latest.needsRemoteSync {
              try self.store.requireOwner(latest, owner)
              guard latest === record, latest.lastModifiedAt == editedAt else {
                self.entries[entry.id] = Entry(id: entry.id, kind: .upload)
                continue
              }
              try self.store.confirmUpload(latest, updatedAt: received, now: self.dateProvider())
            }
          }
        }
        if self.isCurrent(entry) {
          self.entries.removeValue(forKey: entry.id)
        }
      } catch {
        guard self.isCurrent(entry) else { continue }
        var failed = entry
        failed.failures += 1
        failed.readyAt = Self.retryDelay(after: error, failures: failed.failures)
          .map { self.now().addingTimeInterval($0) }
        self.entries[entry.id] = failed
        if failed.readyAt == nil {
          let deleting = entry.kind == .delete
          let context = self.store.component + (deleting ? ".delete" : ".sync")
          let message = deleting
            ? "An item couldn’t be removed online. Refresh to retry."
            : "A change couldn’t sync. It’s still saved on this device."
          self.notifications.post(
            name: .syncNonrecoverableError,
            object: nil,
            userInfo: ["error": message, "context": context])
        }
      }
    }
  }

  private func isCurrent(_ entry: Entry) -> Bool {
    self.ownerID != nil && !Task.isCancelled && self.entries[entry.id]?.ticket == entry.ticket
  }

  static func retryDelay(after error: Error, failures: Int) -> TimeInterval? {
    if let failure = error as? BackendAPIError {
      switch failure {
      case let .server(code, _) where code == 408 || code == 429 || code >= 500: break
      case .transport, .localAuthenticationUnavailable: break
      // A fixture can reach the Worker before its newly created team.
      case .forbidden(message: "forbidden_reference") where Record.self == ScheduledMatchRecord.self: break
      default: return nil
      }
    }
    return min(300, 5 * pow(2, Double(min(6, max(0, failures - 1)))))
  }

  private func publishStatus() {
    let deletes = self.entries.values.count { $0.kind == .delete }
    var info: [String: Any] = [
      "component": store.component, "pendingPushes": self.entries.count - deletes, "pendingDeletions": deletes,
      "signedIn": self.ownerID != nil, "timestamp": self.dateProvider(),
    ]
    info["nextRetry"] = self.entries.values.compactMap(\.readyAt).filter { $0 != .distantPast }.min()
    self.notifications.post(name: .syncStatusUpdate, object: nil, userInfo: info)
  }
}
