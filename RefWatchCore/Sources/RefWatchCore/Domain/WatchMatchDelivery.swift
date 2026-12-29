import Foundation

/// The paired-device protocol for finished matches. The owner is an app user UUID.
public enum WatchMatchDelivery {
  public static let ownerContextKey = "completedMatchOwnerV2"
  public static let scopedAggregateSnapshot = "aggregatesSnapshotV2"

  public struct Key: Hashable, Sendable {
    public let ownerID: UUID
    public let matchID: UUID

    public init(ownerID: UUID, matchID: UUID) {
      self.ownerID = ownerID
      self.matchID = matchID
    }

    public init?(snapshot: CompletedMatch) {
      guard let ownerID = snapshot.ownerId.flatMap(UUID.init(uuidString:)) else { return nil }
      self.init(ownerID: ownerID, matchID: snapshot.id)
    }
  }

  public enum Message: String {
    case completedMatch = "completedMatchV2"
    case savedReceipt = "completedMatchSavedV2"

    public func metadata(for key: Key) -> [String: String] {
      [
        "type": self.rawValue,
        "ownerID": key.ownerID.uuidString,
        "matchID": key.matchID.uuidString,
      ]
    }

    public func key(from metadata: [String: Any]) -> Key? {
      guard metadata["type"] as? String == self.rawValue,
            let ownerID = (metadata["ownerID"] as? String).flatMap(UUID.init(uuidString:)),
            let matchID = (metadata["matchID"] as? String).flatMap(UUID.init(uuidString:))
      else { return nil }
      return Key(ownerID: ownerID, matchID: matchID)
    }
  }

  public static func encode(_ snapshot: CompletedMatch) throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .millisecondsSince1970
    return try encoder.encode(snapshot)
  }

  public static func decode(_ data: Data) throws -> CompletedMatch {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    return try decoder.decode(CompletedMatch.self, from: data)
  }
}
