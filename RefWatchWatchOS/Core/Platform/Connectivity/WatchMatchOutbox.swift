import Foundation
import RefWatchCore

/// The watch keeps each finished result until the phone acknowledges its local save.
@MainActor
struct WatchMatchOutbox {
  let directory: URL

  init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent(
    "CompletedMatchOutbox",
    isDirectory: true))
  {
    self.directory = directory
  }

  func enqueue(_ snapshot: CompletedMatch, key: WatchMatchDelivery.Key) throws {
    let destination = self.file(for: key)
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(),
      withIntermediateDirectories: true)
    // Retries of a frozen completion keep the first snapshot until the phone acknowledges it.
    if FileManager.default.fileExists(atPath: destination.path) {
      return
    }
    try WatchMatchDelivery.encode(snapshot).write(
      to: destination,
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  func pending(for ownerID: UUID) throws -> [(WatchMatchDelivery.Key, URL)] {
    let ownerDirectory = self.directory.appendingPathComponent(ownerID.uuidString, isDirectory: true)
    guard FileManager.default.fileExists(atPath: ownerDirectory.path) else { return [] }
    let files = try FileManager.default.contentsOfDirectory(
      at: ownerDirectory,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles])
    return files.compactMap { file in
      guard file.pathExtension == "json",
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
      return (WatchMatchDelivery.Key(ownerID: ownerID, matchID: id), file)
    }
  }

  func acknowledge(_ key: WatchMatchDelivery.Key) throws {
    let url = self.file(for: key)
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }

  private func file(for key: WatchMatchDelivery.Key) -> URL {
    self.directory.appendingPathComponent(key.ownerID.uuidString, isDirectory: true)
      .appendingPathComponent(key.matchID.uuidString)
      .appendingPathExtension("json")
  }
}
