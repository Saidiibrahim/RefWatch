//
//  AggregateDeltaAckStore.swift
//  RefWatchiOS
//
//  Persists acknowledgement identifiers for watch-originated aggregate deltas
//  so the next snapshot can echo them back reliably.
//

import Foundation

protocol AggregateDeltaAckStoring: AnyObject {
  func recordAck(id: UUID)
  func drainAckIDs() -> [UUID]
}

final class AggregateDeltaAckStore: AggregateDeltaAckStoring {
  private let defaults: UserDefaults
  private let key: String?
  private let queue = DispatchQueue(label: "com.refzone.aggregate.delta.acks")

  init(ownerID: UUID?, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.key = ownerID.map { "com.refzone.aggregate.delta.acks.v2.\($0.uuidString)" }
  }

  func recordAck(id: UUID) {
    queue.async {
      var existing = self.loadLocked()
      existing.insert(id)
      self.persistLocked(existing)
    }
  }

  func drainAckIDs() -> [UUID] {
    queue.sync {
      let current = loadLocked()
      persistLocked([])
      return Array(current)
    }
  }

  private func loadLocked() -> Set<UUID> {
    guard let key else { return [] }
    guard let data = defaults.data(forKey: key) else { return [] }
    do {
      let ids = try JSONDecoder().decode([UUID].self, from: data)
      return Set(ids)
    } catch {
      defaults.removeObject(forKey: key)
      return []
    }
  }

  private func persistLocked(_ ids: Set<UUID>) {
    guard let key else { return }
    if ids.isEmpty {
      defaults.removeObject(forKey: key)
      return
    }
    let encoder = JSONEncoder()
    if let data = try? encoder.encode(Array(ids)) {
      defaults.set(data, forKey: key)
    }
  }
}
