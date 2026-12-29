import Foundation

/// Retry pacing only. The SwiftData record is the authority for outstanding work.
struct MatchSyncPushMetadata: Codable, Equatable {
  let retryCount: Int
  let nextAttempt: Date
}

protocol MatchSyncBacklogStoring: AnyObject {
  func loadPendingPushMetadata() -> [UUID: MatchSyncPushMetadata]
  func updatePendingPushMetadata(_ metadata: MatchSyncPushMetadata, for id: UUID)
  func removePendingPushMetadata(for id: UUID)
}

final class BackendMatchSyncBacklogStore: MatchSyncBacklogStoring {
  private let defaults: UserDefaults
  private let key: String
  private let queue = DispatchQueue(label: "com.refzone.backend.matches.retries")
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  init(defaults: UserDefaults = .standard, scope: String? = nil) {
    self.defaults = defaults
    self.key = "com.refzone.backend.matches.retries." + (scope ?? "default")
  }

  func loadPendingPushMetadata() -> [UUID: MatchSyncPushMetadata] {
    self.queue.sync { self.load() }
  }

  func updatePendingPushMetadata(_ metadata: MatchSyncPushMetadata, for id: UUID) {
    self.queue.async {
      var state = self.load()
      state[id] = metadata
      self.persist(state)
    }
  }

  func removePendingPushMetadata(for id: UUID) {
    self.queue.async {
      var state = self.load()
      guard state.removeValue(forKey: id) != nil else { return }
      self.persist(state)
    }
  }

  private func load() -> [UUID: MatchSyncPushMetadata] {
    guard let data = defaults.data(forKey: key) else { return [:] }
    return (try? self.decoder.decode([UUID: MatchSyncPushMetadata].self, from: data)) ?? [:]
  }

  private func persist(_ state: [UUID: MatchSyncPushMetadata]) {
    if state.isEmpty {
      self.defaults.removeObject(forKey: self.key)
    } else if let data = try? encoder.encode(state) {
      self.defaults.set(data, forKey: self.key)
    }
  }
}
