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
    self.generation = controller.sessionGeneration
    self.states = CurrentValueSubject(.signedIn(
      userId: identity.appUserId,
      email: identity.email,
      displayName: identity.displayName))
    self.subscription = controller.statePublisher.sink { [weak self] _ in
      guard let self, !self.isCurrent else { return }
      self.revoke()
    }
  }

  var isCurrent: Bool {
    !self.revoked && self.controller.matchesSession(subject: self.identity.workosUserId, generation: self.generation)
  }

  var state: AuthState {
    self.isCurrent ? self.states.value : .signedOut
  }

  var currentUserId: String? {
    self.isCurrent ? self.identity.appUserId : nil
  }

  var currentEmail: String? {
    self.isCurrent ? self.identity.email : nil
  }

  var currentDisplayName: String? {
    self.isCurrent ? self.identity.displayName : nil
  }

  var statePublisher: AnyPublisher<AuthState, Never> {
    self.states.removeDuplicates().eraseToAnyPublisher()
  }

  func revoke() {
    guard !self.revoked else { return }
    self.revoked = true
    self.states.send(.signedOut)
    self.onRevoke()
  }

  func handleAccountDenial(_ reason: BackendAccountDenial) {
    guard self.isCurrent else { return }
    self.revoke()
    self.onAccountDenial(reason)
  }

  func assertCurrentSession() throws {
    guard self.isCurrent else { throw WorkOSAuthError.signedOut }
  }

  func sessionToken() async throws -> String {
    try self.assertCurrentSession()
    let token = try await controller.sessionToken(
      forWorkOSUserId: self.identity.workosUserId,
      generation: self.generation)
    try self.assertCurrentSession()
    return token
  }
}
