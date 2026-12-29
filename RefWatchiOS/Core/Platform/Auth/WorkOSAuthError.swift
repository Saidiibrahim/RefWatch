import Foundation

enum WorkOSAuthError: LocalizedError, Equatable {
  case signedOut
  case canceled
  case temporarilyUnavailable
  case authenticationFailed
  case restoreFailed
  case signInFailed
  case signOutFailed

  var errorDescription: String? {
    switch self {
    case .signedOut:
      "Sign in again to continue."
    case .canceled:
      "Sign-in was canceled."
    case .temporarilyUnavailable:
      "Authentication is temporarily unavailable. Try again when you’re connected."
    case .authenticationFailed:
      "Your session could not be verified."
    case .restoreFailed:
      "Your saved session could not be opened. Unlock your device and try again."
    case .signInFailed:
      "Sign-in couldn’t be completed. Try again with your invited RefWatch account."
    case .signOutFailed:
      "Your session couldn’t be cleared. Try signing out again."
    }
  }
}
