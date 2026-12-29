//
//  VenueRecord.swift
//  RefWatchiOS
//
//  SwiftData persistence model for venues.
//  Tracks local state and sync metadata for the API.
//

import Foundation
import SwiftData

/// SwiftData model for persisting venues locally with sync metadata
@Model
final class VenueRecord {
    /// Unique identifier (matches the remote venue.id)
    @Attribute(.unique) var id: UUID

    /// Venue name
    var name: String

    /// City where venue is located (optional)
    var city: String?

    /// Country where venue is located (optional)
    var country: String?

    /// Latitude coordinate for map integration (optional)
    var latitude: Double?

    /// Longitude coordinate for map integration (optional)
    var longitude: Double?

    /// RefWatch account ID for this venue
    var ownerSupabaseId: String?

    /// Local modification timestamp (used for conflict resolution)
    var lastModifiedAt: Date

    /// Remote updated_at timestamp from the API (cursor for incremental sync)
    var remoteUpdatedAt: Date?

    /// Flag indicating this record needs to be sent to the API
    var needsRemoteSync: Bool

    /// Initialize a new venue record
    init(
        id: UUID,
        name: String,
        city: String?,
        country: String?,
        latitude: Double?,
        longitude: Double?,
        ownerSupabaseId: String?,
        lastModifiedAt: Date,
        remoteUpdatedAt: Date?,
        needsRemoteSync: Bool
    ) {
        self.id = id
        self.name = name
        self.city = city
        self.country = country
        self.latitude = latitude
        self.longitude = longitude
        self.ownerSupabaseId = ownerSupabaseId
        self.lastModifiedAt = lastModifiedAt
        self.remoteUpdatedAt = remoteUpdatedAt
        self.needsRemoteSync = needsRemoteSync
    }
}