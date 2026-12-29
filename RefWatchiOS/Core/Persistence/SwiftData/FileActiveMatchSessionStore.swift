import Foundation
import RefWatchCore

@MainActor
final class FileActiveMatchSessionStore: ActiveMatchSessionStoring {
  private let url: URL

  init(directory: URL) {
    self.url = directory.appendingPathComponent("active-match.json")
  }

  func load() throws -> ActiveMatchSessionSnapshot? {
    do {
      return try JSONDecoder().decode(ActiveMatchSessionSnapshot.self, from: Data(contentsOf: self.url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  func save(_ snapshot: ActiveMatchSessionSnapshot) throws {
    try JSONEncoder().encode(snapshot).write(to: self.url, options: .atomic)
  }

  func clear() throws {
    do {
      try FileManager.default.removeItem(at: self.url)
    } catch CocoaError.fileNoSuchFile {
      return
    }
  }
}
