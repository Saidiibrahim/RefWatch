//
//  ScheduleMetadataPersisting.swift
//  RefWatchiOS
//
//  Internal helper so repositories can trigger publisher updates when they
//  mutate SwiftData records directly when merging server updates.
//

import Foundation

@MainActor
protocol ScheduleMetadataPersisting {
    func publishSnapshot()
}
