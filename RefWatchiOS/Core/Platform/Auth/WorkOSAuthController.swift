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

  var isSignedIn: Bool { currentUserId != nil }

  var currentEmail: String? {
    guard case let .signedIn(_, email, _) = state else { return nil }
    return email
  }

  var currentDisplayName: String? {
    guard case let .signedIn(_, _, displayName) = state else { return nil }
    return displayName
  }

  var statePublisher: AnyPublisher<AuthState, Never> {
    $state.removeDuplicates().eraseToAnyPublisher()
  }

  var authStateResolvedPublisher: AnyPublisher<Bool, Never> {
    $isAuthStateResolved.removeDuplicates().eraseToAnyPublisher()
  }

  func restoreSessionIfAvailable() async {
    guard !isAuthStateResolved, !isPerformingAction else { return }
    isPerformingAction = true
    lastError = nil
    do {
      publish(try await adapter.restoreUser())
    } catch {
      lastError = .restoreFailed
    }
    isPerformingAction = false
    if let callback = pendingCallback {
      pendingCallback = nil
      await handleCallback(callback)
    }
  }

  func signIn() async {
    guard isAuthStateResolved, currentUserId == nil, !isPerformingAction else { return }
    await finishSignIn { try await self.adapter.signIn() }
  }

  func handleCallback(_ url: URL) async {
    guard WorkOSSDKAuthAdapter.isCallbackURL(url), currentUserId == nil else { return }
    if !isAuthStateResolved && isPerformingAction {
      pendingCallback = url
      return
    }
    guard !isPerformingAction else { return }
    await finishSignIn { try await self.adapter.completeSignIn(callbackURL: url) }
  }

  func signOut() async throws {
    guard !isPerformingAction else { return }
    isPerformingAction = true
    defer { isPerformingAction = false }

    do {
      try await adapter.signOut()
      publish(nil)
      lastError = nil
    } catch {
      lastError = .signOutFailed
      throw WorkOSAuthError.signOutFailed
    }
  }

  func sessionToken() async throws -> String {
    guard let subject = currentUserId else { throw WorkOSAuthError.signedOut }
    return try await sessionToken(forWorkOSUserId: subject, generation: sessionGeneration)
  }

  func sessionToken(forWorkOSUserId subject: String, generation: UUID) async throws -> String {
    guard matchesSession(subject: subject, generation: generation) else {
      throw WorkOSAuthError.signedOut
    }
    do {
      let token = try await adapter.sessionToken(forWorkOSUserId: subject)
      guard matchesSession(subject: subject, generation: generation) else {
        throw WorkOSAuthError.signedOut
      }
      return token
    } catch WorkOSAuthError.signedOut {
      if matchesSession(subject: subject, generation: generation) { publish(nil) }
      throw WorkOSAuthError.signedOut
    }
  }

  func matchesSession(subject: String, generation: UUID) -> Bool {
    currentUserId == subject && sessionGeneration == generation
  }

  private func finishSignIn(_ operation: () async throws -> WorkOSUserSnapshot) async {
    isPerformingAction = true
    lastError = nil
    defer { isPerformingAction = false }
    do {
      publish(try await operation())
    } catch WorkOSAuthError.temporarilyUnavailable {
      lastError = .temporarilyUnavailable
    } catch WorkOSAuthError.canceled {
      // Browser cancellation returns to the sign-in screen.
    } catch is CancellationError {
      return
    } catch {
      lastError = .signInFailed
    }
  }

  private func publish(_ user: WorkOSUserSnapshot?) {
    if currentUserId != user?.id { sessionGeneration = UUID() }
    state = user.map {
      .signedIn(userId: $0.id, email: $0.email, displayName: $0.displayName)
    } ?? .signedOut
    isAuthStateResolved = true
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
  func restoreUser() async throws -> WorkOSUserSnapshot? { nil }
  func signIn() async throws -> WorkOSUserSnapshot { throw WorkOSAuthError.signInFailed }
  func completeSignIn(callbackURL: URL) async throws -> WorkOSUserSnapshot { throw WorkOSAuthError.signInFailed }
  func sessionToken(forWorkOSUserId subject: String) async throws -> String { "preview-session-token" }
  func signOut() async throws {}
}
