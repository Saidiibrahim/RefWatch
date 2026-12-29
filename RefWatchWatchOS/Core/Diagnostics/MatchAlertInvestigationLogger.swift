//
//  MatchAlertInvestigationLogger.swift
//  RefWatchWatchOS
//
//  Description: Temporary structured logging for the repeating lifecycle-alert
//  investigation on physical watch hardware.
//

#if os(watchOS)
import OSLog
import RefWatchCore

enum MatchAlertInvestigationLogger {
  #if DEBUG
  private static let logger = Logger(subsystem: "RefWatchWatchOS", category: "matchAlertInvestigation")
  #endif

  /// Unified logging records the time. Release does not evaluate diagnostic expressions.
  static func timestamped(_ message: @autoclosure () -> String) {
    #if DEBUG
    let state = message()
    self.logger.debug("\(state, privacy: .private)")
    #endif
  }
}

extension MatchLifecycleHapticCue {
  var debugName: String {
    switch self {
    case let .periodBoundaryReached(boundaryDecision):
      "periodBoundaryReached.\(boundaryDecision.rawValue)"
    case .halftimeDurationReached:
      "halftimeDurationReached"
    }
  }
}
#endif
