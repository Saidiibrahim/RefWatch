import Foundation
import SwiftData

/// Stored in the same per-account database and save as the row being removed.
@Model
final class PendingCollectionDeletion {
  @Attribute(.unique) var key: String
  var collection: String
  var rowID: UUID

  init(collection: String, rowID: UUID) {
    self.key = Self.key(collection: collection, rowID: rowID)
    self.collection = collection
    self.rowID = rowID
  }

  static func key(collection: String, rowID: UUID) -> String {
    "\(collection):\(rowID.uuidString)"
  }
}
