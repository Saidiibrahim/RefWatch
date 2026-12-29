//
//  MatchHistoryService.swift
//  RefWatchCore
//
//  Codable persistence for completed matches and logs.
//  Stores an array of CompletedMatch as JSON in the app Documents directory.
//

import Foundation

// MARK: - Protocol

@MainActor
public protocol MatchHistoryStoring {
  func loadAll() throws -> [CompletedMatch]
  func save(_ match: CompletedMatch) throws
  func delete(id: UUID) throws
  func wipeAll() throws
}

// Convenience pagination helper without breaking existing protocol call sites
extension MatchHistoryStoring {
  public func loadRecent(_ limit: Int = 50) -> [CompletedMatch] {
    let all = (try? loadAll()) ?? []
    return Array(all.prefix(limit))
  }
}

// MARK: - Service

@MainActor
public final class MatchHistoryService: MatchHistoryStoring {
  private let fileURL: URL

  // Inject base directory for tests; defaults to Documents directory in app container
  public init(baseDirectory: URL? = nil) {
    if let base = baseDirectory {
      self.fileURL = base.appendingPathComponent("completed_matches.json")
    } else {
      // Guard documents directory discovery to avoid force-unwrap crashes
      if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
        self.fileURL = docs.appendingPathComponent("completed_matches.json")
      } else {
        // Fall back to a temp-based appData folder (best-effort)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("appData", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        self.fileURL = tmp.appendingPathComponent("completed_matches.json")
        #if DEBUG
        print("DEBUG: Documents directory missing. Using temporary appData for persistence.")
        #endif
      }
    }
  }

  // MARK: - Public API

  public func loadAll() throws -> [CompletedMatch] {
    try self.loadFromDisk().sorted { $0.completedAt > $1.completedAt }
  }

  public func save(_ match: CompletedMatch) throws {
    var matches = try self.loadFromDisk()
    guard !matches.contains(where: { $0.id == match.id }) else { return }
    matches.append(match)
    try self.saveToDisk(matches)
  }

  public func delete(id: UUID) throws {
    let remaining = try self.loadFromDisk().filter { $0.id != id }
    try self.saveToDisk(remaining)
  }

  public func wipeAll() throws {
    try self.saveToDisk([])
  }

  // MARK: - Disk Helpers

  private func loadFromDisk() throws -> [CompletedMatch] {
    let fm = FileManager.default
    if !fm.fileExists(atPath: self.fileURL.path) {
      return []
    }
    do {
      let data = try Data(contentsOf: fileURL)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      return try decoder.decode([CompletedMatch].self, from: data)
    } catch {
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: .syncNonrecoverableError, object: nil, userInfo: [
          "error": "history load failed",
          "context": "core.history.loadFromDisk",
        ])
      }
      throw error
    }
  }

  private func saveToDisk(_ items: [CompletedMatch]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    do {
      let data = try encoder.encode(items)
      // Atomic write
      try data.write(to: self.fileURL, options: .atomic)
      // Re-apply file protection and backup exclusion after atomic replace
      self.applyProtectionAndExclusion()
    } catch {
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: .syncNonrecoverableError, object: nil, userInfo: [
          "error": "history save failed",
          "context": "core.history.saveToDisk",
        ])
      }
      throw error
    }
  }

  /// Applies data protection and excludes file from backup. Best-effort; logs in DEBUG on failure.
  private func applyProtectionAndExclusion() {
    // Set file protection: accessible after first unlock following boot
    do {
      try FileManager.default.setAttributes(
        [FileAttributeKey.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: self.fileURL.path)
    } catch {
      #if DEBUG
      print("DEBUG: Failed to set file protection on completed_matches.json: \(error)")
      #endif
    }

    // Exclude from backups (on-device only)
    do {
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      var url = self.fileURL // setResourceValues mutates
      try url.setResourceValues(values)
    } catch {
      #if DEBUG
      print("DEBUG: Failed to exclude completed_matches.json from backup: \(error)")
      #endif
    }
  }
}
