import Combine
import Foundation
import RefWatchCore

struct WorkOSUserSnapshot: Equatable, Sendable {
  let id: String
  let email: String?
  let displayName: String?
}

@MainActor
protocol WorkOSAuthAdapting: AnyObject {
  func restoreUser() async throws -> WorkOSUserSnapshot?
  func signIn() async throws -> WorkOSUserSnapshot
  func completeSignIn(callbackURL: URL) async throws -> WorkOSUserSnapshot
  func sessionToken(forWorkOSUserId subject: String) async throws -> String
  func signOut() async throws
}

@MainActor
final class WorkOSAuthController: ObservableObject, @preconcurrency AuthStateProviding, SessionTokenProviding {
  @Published private(set) var state: AuthState = .signedOut
  @Published private(set) var isAuthStateResolved = false
  @Published private(set) var isPerformingAction = false
  @Published private(set) var lastError: WorkOSAuthError?

  private let adapter: any WorkOSAuthAdapting
  private var pendingCallback: URL?
  private(set) var sessionGeneration = UUID()

  init(adapter: any WorkOSAuthAdapting) {
    self.adapter = adapter
  }

  var currentUserId: String? {
    guard case let .signedIn(userId, _, _) = state else { return nil }
    return userId
  }

  var isSignedIn: Bool {
    self.currentUserId != nil
  }

  var currentEmail: String? {
    guard case let .signedIn(_, email, _) = state else { return nil }
    return email
  }

  var currentDisplayName: String? {
    guard case let .signedIn(_, _, displayName) = state else { return nil }
    return displayName
  }

  var statePublisher: AnyPublisher<AuthState, Never> {
    self.$state.removeDuplicates().eraseToAnyPublisher()
  }

  var authStateResolvedPublisher: AnyPublisher<Bool, Never> {
    self.$isAuthStateResolved.removeDuplicates().eraseToAnyPublisher()
  }

  func restoreSessionIfAvailable() async {
    guard !self.isAuthStateResolved, !self.isPerformingAction else { return }
    self.isPerformingAction = true
    self.lastError = nil
    do {
      try await self.publish(self.adapter.restoreUser())
    } catch {
      self.lastError = .restoreFailed
    }
    self.isPerformingAction = false
    if let callback = pendingCallback {
      self.pendingCallback = nil
      await self.handleCallback(callback)
    }
  }

  func signIn() async {
    guard self.isAuthStateResolved, self.currentUserId == nil, !self.isPerformingAction else { return }
    await self.finishSignIn { try await self.adapter.signIn() }
  }

  func handleCallback(_ url: URL) async {
    guard WorkOSSDKAuthAdapter.isCallbackURL(url), self.currentUserId == nil else { return }
    if !self.isAuthStateResolved, self.isPerformingAction {
      self.pendingCallback = url
      return
    }
    guard !self.isPerformingAction else { return }
    await self.finishSignIn { try await self.adapter.completeSignIn(callbackURL: url) }
  }

  func signOut() async throws {
    guard !self.isPerformingAction else { return }
    self.isPerformingAction = true
    defer { isPerformingAction = false }

    do {
      try await self.adapter.signOut()
      self.publish(nil)
      self.lastError = nil
    } catch {
      self.lastError = .signOutFailed
      throw WorkOSAuthError.signOutFailed
    }
  }

  func sessionToken() async throws -> String {
    guard let subject = currentUserId else { throw WorkOSAuthError.signedOut }
    return try await self.sessionToken(forWorkOSUserId: subject, generation: self.sessionGeneration)
  }

  func sessionToken(forWorkOSUserId subject: String, generation: UUID) async throws -> String {
    guard self.matchesSession(subject: subject, generation: generation) else {
      throw WorkOSAuthError.signedOut
    }
    do {
      let token = try await adapter.sessionToken(forWorkOSUserId: subject)
      guard self.matchesSession(subject: subject, generation: generation) else {
        throw WorkOSAuthError.signedOut
      }
      return token
    } catch WorkOSAuthError.signedOut {
      if self.matchesSession(subject: subject, generation: generation) {
        self.publish(nil)
      }
      throw WorkOSAuthError.signedOut
    }
  }

  func matchesSession(subject: String, generation: UUID) -> Bool {
    self.currentUserId == subject && self.sessionGeneration == generation
  }

  private func finishSignIn(_ operation: () async throws -> WorkOSUserSnapshot) async {
    self.isPerformingAction = true
    self.lastError = nil
    defer { isPerformingAction = false }
    do {
      try await self.publish(operation())
    } catch WorkOSAuthError.temporarilyUnavailable {
      self.lastError = .temporarilyUnavailable
    } catch WorkOSAuthError.canceled {
      // Browser cancellation returns to the sign-in screen.
    } catch is CancellationError {
      return
    } catch {
      self.lastError = .signInFailed
    }
  }

  private func publish(_ user: WorkOSUserSnapshot?) {
    if self.currentUserId != user?.id {
      self.sessionGeneration = UUID()
    }
    self.state = user.map {
      .signedIn(userId: $0.id, email: $0.email, displayName: $0.displayName)
    } ?? .signedOut
    self.isAuthStateResolved = true
  }
}

extension WorkOSAuthController {
  static func previewSignedIn(
    userId: String = "67d622c8-9976-4e8c-b47b-1883495e21a9",
    email: String = "referee@example.com",
    displayName: String = "Preview Referee") -> WorkOSAuthController
  {
    let controller = WorkOSAuthController(adapter: PreviewWorkOSAuthAdapter())
    controller.publish(WorkOSUserSnapshot(id: userId, email: email, displayName: displayName))
    return controller
  }

  static func previewSignedOut() -> WorkOSAuthController {
    let controller = WorkOSAuthController(adapter: PreviewWorkOSAuthAdapter())
    controller.publish(nil)
    return controller
  }
}

@MainActor
private final class PreviewWorkOSAuthAdapter: WorkOSAuthAdapting {
  func restoreUser() async throws -> WorkOSUserSnapshot? {
    nil
  }

  func signIn() async throws -> WorkOSUserSnapshot {
    throw WorkOSAuthError.signInFailed
  }

  func completeSignIn(callbackURL: URL) async throws -> WorkOSUserSnapshot {
    throw WorkOSAuthError.signInFailed
  }

  func sessionToken(forWorkOSUserId subject: String) async throws -> String {
    "preview-session-token"
  }

  func signOut() async throws {}
}
