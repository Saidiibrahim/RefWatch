import Foundation
import WorkOS
import WorkOSAuthKit

@MainActor
final class WorkOSSDKAuthAdapter: WorkOSAuthAdapting {
  static let callbackScheme = "ai.ibby.refwatch"
  static let callbackURI = callbackScheme + "://auth/callback"

  private let sessions: SessionManager
  private let authKit: AuthKitSignIn

  init(clientId: String, stateStore: (any PKCEStateStore)? = nil) {
    let client = PublicClient(clientID: clientId)
    let sessions = SessionManager(client: client, store: KeychainSessionStore(account: clientId))
    self.sessions = sessions
    authKit = AuthKitSignIn(
      client: client,
      redirectUri: Self.callbackURI,
      sessions: sessions,
      stateStore: stateStore ?? KeychainPKCEStateStore(account: clientId))
  }

  func restoreUser() async throws -> WorkOSUserSnapshot? {
    guard case let .signedIn(session) = try await sessions.restore() else { return nil }
    guard let user = session.user else {
      try await sessions.signOut()
      return nil
    }
    return Self.snapshot(user)
  }

  func authorizationURL() async throws -> URL {
    // The SDK defaults to no provider, which cannot start hosted AuthKit.
    try await authKit.start(options: .init(provider: "authkit"))
  }

  func signIn() async throws -> WorkOSUserSnapshot {
    guard let anchor = WorkOSBrowserSession.foregroundAnchor() else {
      throw WorkOSAuthError.signInFailed
    }
    let authorizationURL = try await authorizationURL()
    let browser = WorkOSBrowserSession(anchor: anchor)
    defer { withExtendedLifetime(browser) {} }
    do {
      let callbackURL = try await browser.open(authorizationURL, callbackScheme: Self.callbackScheme)
      try Task.checkCancellation()
      return try await completeSignIn(callbackURL: callbackURL)
    } catch {
      try? await authKit.cancel()
      throw error
    }
  }

  func completeSignIn(callbackURL: URL) async throws -> WorkOSUserSnapshot {
    guard Self.isCallbackURL(callbackURL) else { throw WorkOSAuthError.signInFailed }
    do {
      let response = try await authKit.complete(callbackURL: callbackURL)
      return Self.snapshot(response.user)
    } catch let error as WorkOSError {
      throw Self.authError(for: error)
    }
  }

  func sessionToken(forWorkOSUserId subject: String) async throws -> String {
    guard case let .signedIn(previous) = await sessions.state, previous.user?.id == subject else {
      throw WorkOSAuthError.signedOut
    }
    let token: String?
    do {
      token = try await sessions.accessToken()
    } catch let error as WorkOSError {
      throw Self.authError(for: error)
    }
    guard let token else { throw WorkOSAuthError.signedOut }
    guard case let .signedIn(current) = await sessions.state, current.user?.id == subject else {
      throw WorkOSAuthError.signedOut
    }
    // A concurrent refresh can replace the token, including after a sign-out.
    guard token == current.accessToken else { throw WorkOSAuthError.temporarilyUnavailable }
    return token
  }

  func signOut() async throws {
    try await authKit.cancel()
    try await sessions.signOut()
  }

  private static func authError(for error: WorkOSError) -> WorkOSAuthError {
    switch error {
    case .network, .rateLimitExceeded, .server: .temporarilyUnavailable
    default: .authenticationFailed
    }
  }

  static func isCallbackURL(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme == callbackScheme, parts.host == "auth", parts.percentEncodedPath == "/callback",
          parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
          let query = parts.queryItems
    else { return false }
    let fields = Dictionary(grouping: query, by: \.name)
    let state = fields["state"] ?? []
    let code = fields["code"] ?? []
    let error = fields["error"] ?? []
    guard state.count == 1, state[0].value?.isEmpty == false,
          code.count + error.count == 1, (fields["error_description"] ?? []).count <= 1
    else { return false }
    return (code.first ?? error.first)?.value?.isEmpty == false
  }

  private static func snapshot(_ user: WorkOS.User) -> WorkOSUserSnapshot {
    let name = [user.firstName, user.lastName]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    return WorkOSUserSnapshot(id: user.id, email: user.email, displayName: name.isEmpty ? nil : name)
  }
}
