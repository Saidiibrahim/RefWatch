import Foundation

nonisolated enum BackendAccountDenial: Equatable, Sendable {
  case disabled
  case mappingRequired
  case sessionRejected
  case deletionPending(requestedAt: Date?)

  init?(code: String, requestedAt: Date?) {
    switch code {
    case "account_disabled": self = .disabled
    case "account_mapping_required": self = .mappingRequired
    case "account_deletion_pending": self = .deletionPending(requestedAt: requestedAt)
    default: return nil
    }
  }

  var userMessage: String {
    switch self {
    case .disabled: "This account no longer has access to RefWatch."
    case .mappingRequired: "This account hasn’t been invited to RefWatch."
    case .sessionRejected: "Your RefWatch session is no longer valid. Sign in again to continue."
    case .deletionPending: "This account is awaiting deletion."
    }
  }
}

enum BackendAPIError: LocalizedError, Equatable {
  case invalidRequest
  case invalidResponse
  case localAuthenticationUnavailable(message: String?)
  case unauthenticated(message: String?)
  case forbidden(message: String?)
  case accountDenied(BackendAccountDenial)
  case validation(message: String?, details: Data?)
  case server(status: Int, message: String?)
  case encoding(message: String)
  case decoding(message: String)
  case transport(message: String)

  var errorDescription: String? {
    switch self {
    case .invalidRequest:
      "The backend request could not be created."
    case .invalidResponse:
      "The backend returned an invalid response."
    case let .localAuthenticationUnavailable(message):
      message ?? "The current session token is unavailable."
    case let .unauthenticated(message):
      message ?? "Sign in again to continue."
    case let .forbidden(message):
      message ?? "You do not have permission to perform this action."
    case let .accountDenied(reason):
      reason.userMessage
    case let .validation(message, _):
      message ?? "The backend rejected the request."
    case let .server(status, message):
      message ?? "The backend request failed with HTTP \(status)."
    case let .encoding(message), let .decoding(message), let .transport(message):
      message
    }
  }
}
