import Combine
import Foundation
import RefWatchCore

/// An account's repositories keep this session binding for their entire lifetime.
@MainActor
final class AccountSessionAccess: @preconcurrency AuthStateProviding, SessionTokenProviding {
  private let identity: AuthenticatedIdentity
  private let controller: WorkOSAuthController
  private let generation: UUID
  private let states: CurrentValueSubject<AuthState, Never>
  private let onRevoke: () -> Void
  private let onAccountDenial: (BackendAccountDenial) -> Void
  private var subscription: AnyCancellable?
  private var revoked = false

  init(
    identity: AuthenticatedIdentity,
    controller: WorkOSAuthController,
    onRevoke: @escaping () -> Void = {},
    onAccountDenial: @escaping (BackendAccountDenial) -> Void = { _ in })
  {
    self.identity = identity
    self.controller = controller
    self.onRevoke = onRevoke
    self.onAccountDenial = onAccountDenial
    generation = controller.sessionGeneration
    states = CurrentValueSubject(.signedIn(userId: identity.appUserId, email: identity.email, displayName: identity.displayName))
    subscription = controller.statePublisher.sink { [weak self] _ in
      guard let self, !self.isCurrent else { return }
      self.revoke()
    }
  }

  var isCurrent: Bool {
    !revoked && controller.matchesSession(subject: identity.workosUserId, generation: generation)
  }

  var state: AuthState { isCurrent ? states.value : .signedOut }
  var currentUserId: String? { isCurrent ? identity.appUserId : nil }
  var currentEmail: String? { isCurrent ? identity.email : nil }
  var currentDisplayName: String? { isCurrent ? identity.displayName : nil }
  var statePublisher: AnyPublisher<AuthState, Never> { states.removeDuplicates().eraseToAnyPublisher() }

  func revoke() {
    guard !revoked else { return }
    revoked = true
    states.send(.signedOut)
    onRevoke()
  }

  func handleAccountDenial(_ reason: BackendAccountDenial) {
    guard isCurrent else { return }
    revoke()
    onAccountDenial(reason)
  }

  func assertCurrentSession() throws {
    guard isCurrent else { throw WorkOSAuthError.signedOut }
  }

  func sessionToken() async throws -> String {
    try assertCurrentSession()
    let token = try await controller.sessionToken(forWorkOSUserId: identity.workosUserId, generation: generation)
    try assertCurrentSession()
    return token
  }
}
