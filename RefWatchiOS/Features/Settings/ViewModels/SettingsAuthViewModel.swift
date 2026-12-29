import Combine
import Foundation

@MainActor
final class SettingsAuthViewModel: ObservableObject {
  enum Action {
    case signOut
    case requestDeletion
  }

  @Published private(set) var action: Action?
  @Published var alertMessage: String?
  private let auth: WorkOSAuthController

  init(auth: WorkOSAuthController) {
    self.auth = auth
  }

  func signOut() async {
    guard action == nil else { return }
    action = .signOut
    defer { action = nil }
    do {
      try await auth.signOut()
      alertMessage = nil
    } catch {
      alertMessage = WorkOSAuthError.signOutFailed.errorDescription
    }
  }

  func requestDeletion(_ submit: () async throws -> Void) async {
    guard action == nil else { return }
    action = .requestDeletion
    defer { action = nil }
    do {
      try await submit()
      alertMessage = nil
    } catch is CancellationError {
      return
    } catch {
      alertMessage = "We couldn’t confirm your request. Try again to check whether it was received."
    }
  }
}
