import Combine
import Foundation

enum MatchRecoveryReason: String {
  case newerOnlineResult
  case receiptMismatch
  case removedOnline
  case needsAttention

  var title: String {
    switch self {
    case .newerOnlineResult: "A newer result is online"
    case .receiptMismatch: "The upload could not be verified"
    case .removedOnline: "The result was deleted online"
    case .needsAttention: "This result needs attention"
    }
  }
}

struct MatchRecoverySession: Equatable {
  let ownerId: UUID
  let generation: UUID
}

struct MatchRecoverySummary: Identifiable {
  let id: UUID
  let homeTeam: String
  let awayTeam: String
  let homeScore: Int
  let awayScore: Int
  let completedAt: Date
  let eventCount: Int?
  let reason: MatchRecoveryReason
}

@MainActor
protocol MatchRecoveryReading: AnyObject {
  var recoverySession: MatchRecoverySession? { get }
  var recoverySessionPublisher: AnyPublisher<MatchRecoverySession?, Never> { get }
  func recoverySummaries() throws -> [MatchRecoverySummary]
  func recoveryExport(id: UUID, session: MatchRecoverySession) throws -> Data
}
