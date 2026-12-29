//
//  PersistedActiveMatchSessionStore.swift
//  RefWatchWatchOS
//
//  Description: Atomic file-backed persistence for unfinished-match snapshots
//  used during watch relaunch and workout recovery flows.
//

import Foundation
import RefWatchCore

/// Stores the current unfinished match, including any pending final result.
final class PersistedActiveMatchSessionStore: ActiveMatchSessionStoring {
  private static let storeKey = "active_match_session_snapshot_v1"
  #if DEBUG
  private static let uiTestSnapshotEnvKey = "REFWATCH_ACTIVE_MATCH_SNAPSHOT_BASE64"
  private static let uiTestProcessEnvKey = "REFWATCH_UI_TEST_PROCESS"
  private static let uiTestLaunchArgument = "--refwatch-ui-testing"
  #endif
  private static let defaultAppGroupId: String = Bundle.main
    .object(forInfoDictionaryKey: "APP_GROUP_ID") as? String ?? "group.refwatch.shared"

  private let defaults: UserDefaults?
  private let fileURL: URL
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  init(suiteName: String? = nil, directory: URL = .applicationSupportDirectory) {
    let resolvedSuiteName = suiteName ?? Self.defaultAppGroupId
    self.defaults = UserDefaults(suiteName: resolvedSuiteName) ?? .standard
    self.fileURL = directory.appendingPathComponent("ActiveMatchSession.json")
  }

  func load() throws -> ActiveMatchSessionSnapshot? {
    #if DEBUG
    if Self.isRunningUITests,
       let encodedSnapshot = ProcessInfo.processInfo.environment[Self.uiTestSnapshotEnvKey],
       let data = Data(base64Encoded: encodedSnapshot)
    {
      return try self.decoder.decode(ActiveMatchSessionSnapshot.self, from: data)
    }
    if Self.isRunningUITests {
      // Each UI test starts from idle unless it explicitly supplies a restore
      // fixture. This prevents an unfinished match from one process launch from
      // contaminating the next test while preserving production recovery.
      try self.clear()
      return nil
    }
    #endif
    do {
      let data = try Data(contentsOf: self.fileURL)
      return try self.decoder.decode(ActiveMatchSessionSnapshot.self, from: data)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      guard let data = self.defaults?.data(forKey: Self.storeKey) else { return nil }
      let snapshot = try self.decoder.decode(ActiveMatchSessionSnapshot.self, from: data)
      try self.save(snapshot)
      return snapshot
    }
  }

  func save(_ snapshot: ActiveMatchSessionSnapshot) throws {
    let data = try self.encoder.encode(snapshot)
    try FileManager.default.createDirectory(
      at: self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: self.fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    self.defaults?.removeObject(forKey: Self.storeKey)
  }

  func clear() throws {
    self.defaults?.removeObject(forKey: Self.storeKey)
    do {
      try FileManager.default.removeItem(at: self.fileURL)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      // Idempotent after successful completion or a reset.
    }
  }

  #if DEBUG
  private static var isRunningUITests: Bool {
    let process = ProcessInfo.processInfo
    return process.environment[Self.uiTestProcessEnvKey] == "1"
      && process.arguments.contains(Self.uiTestLaunchArgument)
  }
  #endif
}
