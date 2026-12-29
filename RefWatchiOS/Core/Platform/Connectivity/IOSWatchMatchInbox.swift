import Foundation
import RefWatchCore

@MainActor
protocol WatchMatchHistoryStoring: MatchHistoryStoring {
  /// Returns the durable result, including prior edits. A tombstone has no result to return.
  func saveWatchResultIfAbsent(_ match: CompletedMatch) throws -> CompletedMatch?
}

/// Stages WatchConnectivity files before Apple removes the temporary transfer URL.
/// Each account has its own inbox and saved receipts.
nonisolated struct IOSWatchMatchInbox: Sendable {
  let directory: URL

  init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("WatchMatchInbox", isDirectory: true)) {
    self.directory = directory
  }

  func stage(_ data: Data, key: WatchMatchDelivery.Key) throws {
    guard !self.isSaved(key) else { return }
    try self.writeIfAbsent(data, to: self.pendingFile(for: key))
  }

  func quarantineLegacy(_ data: Data, id: UUID) throws {
    let quarantine = self.directory.appendingPathComponent("Unassigned", isDirectory: true)
    let file = quarantine.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    try self.writeIfAbsent(data, to: file)
  }

  func pending(for ownerID: UUID) throws -> [WatchMatchDelivery.Key] {
    let ownerDirectory = self.ownerDirectory(ownerID)
    guard FileManager.default.fileExists(atPath: ownerDirectory.path) else { return [] }
    let files = try FileManager.default.contentsOfDirectory(
      at: ownerDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    return files.compactMap { file in
      guard file.pathExtension == "json",
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
      return WatchMatchDelivery.Key(ownerID: ownerID, matchID: id)
    }
  }

  func snapshot(for key: WatchMatchDelivery.Key) throws -> CompletedMatch {
    try WatchMatchDelivery.decode(Data(contentsOf: self.pendingFile(for: key)))
  }

  func isSaved(_ key: WatchMatchDelivery.Key) -> Bool {
    FileManager.default.fileExists(atPath: self.receiptFile(for: key).path)
  }

  func markSaved(_ key: WatchMatchDelivery.Key) throws {
    try self.writeIfAbsent(Data(), to: self.receiptFile(for: key))
    self.removePending(key)
  }

  func removePending(_ key: WatchMatchDelivery.Key) {
    // A durable receipt for this key already exists. A later drain can retry cleanup.
    try? FileManager.default.removeItem(at: self.pendingFile(for: key))
  }

  private func pendingFile(for key: WatchMatchDelivery.Key) -> URL {
    self.ownerDirectory(key.ownerID).appendingPathComponent(key.matchID.uuidString).appendingPathExtension("json")
  }

  private func receiptFile(for key: WatchMatchDelivery.Key) -> URL {
    self.ownerDirectory(key.ownerID).appendingPathComponent(key.matchID.uuidString).appendingPathExtension("saved")
  }

  private func ownerDirectory(_ ownerID: UUID) -> URL {
    self.directory.appendingPathComponent(ownerID.uuidString, isDirectory: true)
  }

  private func writeIfAbsent(_ data: Data, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard !FileManager.default.fileExists(atPath: file.path) else { return }
    try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
