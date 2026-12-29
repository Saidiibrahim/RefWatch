//
//  ConnectivitySyncProviding.swift
//  RefWatchCore
//
//  Abstraction for watch<->phone sync of match snapshots
//

import Foundation

public protocol ConnectivitySyncProviding {
  @MainActor var completedMatchOwnerID: UUID? { get }
  /// Queues a bound match durably before returning.
  @MainActor func sendCompletedMatch(_ match: CompletedMatch) throws
}

// Extended, optional API for lightweight schedule status updates (watch → iOS).
public protocol ConnectivitySyncProvidingExtended: ConnectivitySyncProviding {
  @MainActor func sendScheduleStatusUpdate(scheduledId: UUID, status: String, ownerID: UUID?)
}

