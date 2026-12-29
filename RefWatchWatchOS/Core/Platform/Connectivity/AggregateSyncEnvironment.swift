//
//  AggregateSyncEnvironment.swift
//  RefWatchWatchOS
//
//  Shared container exposing aggregate sync dependencies to SwiftUI.
//

import Foundation
import RefWatchCore

@MainActor
final class AggregateSyncEnvironment: ObservableObject {
  let libraryStore: WatchAggregateLibraryStore
  let chunkStore: WatchAggregateSnapshotChunkStore
  let deltaStore: WatchAggregateDeltaOutboxStore
  let coordinator: WatchAggregateSyncCoordinator
  let connectivity: WatchConnectivitySyncClient

  @Published private(set) var status: AggregateSyncStatusRecord
  @Published private(set) var ownerID: UUID?
  @Published private(set) var librarySnapshot: MatchLibrarySnapshot

  init(
    libraryStore: WatchAggregateLibraryStore,
    chunkStore: WatchAggregateSnapshotChunkStore,
    deltaStore: WatchAggregateDeltaOutboxStore,
    coordinator: WatchAggregateSyncCoordinator,
    connectivity: WatchConnectivitySyncClient
  ) {
    self.libraryStore = libraryStore
    self.chunkStore = chunkStore
    self.deltaStore = deltaStore
    self.coordinator = coordinator
    self.connectivity = connectivity
    self.status = coordinator.currentStatus()
    self.ownerID = connectivity.completedMatchOwnerID
    self.librarySnapshot = MatchLibrarySnapshot()
    self.refreshLibrary()

    coordinator.statusDidChange = { [weak self] newStatus in
      self?.status = newStatus
    }
    coordinator.libraryDidChange = { [weak self] in
      self?.refreshLibrary()
    }
    connectivity.completedMatchOwnerDidChange = { [weak self] in self?.refreshLibrary() }
  }

  func loadInboundHistory() -> [AggregateHistoryRecord] {
    guard self.canReadCachedLibrary else { return [] }
    return (try? self.libraryStore.fetchInboundHistory(limit: 100, cutoffDays: 90)) ?? []
  }

  private var canReadCachedLibrary: Bool {
    guard let ownerID = self.ownerID else { return false }
    return self.coordinator.currentStatus().libraryOwnerID == ownerID
  }

  private func refreshLibrary() {
    self.ownerID = self.connectivity.completedMatchOwnerID
    self.librarySnapshot = self.canReadCachedLibrary
      ? (try? self.libraryStore.makeMatchLibrarySnapshot()) ?? MatchLibrarySnapshot()
      : MatchLibrarySnapshot()
  }
}
