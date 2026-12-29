import Foundation

@MainActor
final class BackendIdentityProvider: AuthenticatedIdentityProviding {
  private let client: BackendAPIClient
  private let defaults: UserDefaults
  private let cacheKey: String
  private var cachedIdentity: AuthenticatedIdentity?

  init(client: BackendAPIClient, environment: BackendEnvironment, defaults: UserDefaults = .standard) {
    self.client = client
    self.defaults = defaults
    cacheKey = environment.identityCacheKey
    if let data = defaults.data(forKey: cacheKey),
       let identity = try? JSONDecoder().decode(AuthenticatedIdentity.self, from: data),
       UUID(uuidString: identity.appUserId) != nil
    {
      cachedIdentity = identity
    }
  }

  func authenticatedIdentity(
    forWorkOSUserId subject: String,
    forceRefresh: Bool) async throws -> AuthenticatedIdentity
  {
    let offlineFallback = !forceRefresh && cachedIdentity?.workosUserId == subject ? cachedIdentity : nil
    do {
      let identity: AuthenticatedIdentity = try await client.send(path: "/api/me")
      try Task.checkCancellation()
      guard identity.workosUserId == subject, UUID(uuidString: identity.appUserId) != nil else {
        throw BackendAPIError.unauthenticated(message: "Your RefWatch account does not match this session.")
      }
      cachedIdentity = identity
      if let data = try? JSONEncoder().encode(identity) {
        defaults.set(data, forKey: cacheKey)
      }
      return identity
    } catch let error as BackendAPIError {
      try Task.checkCancellation()
      switch error {
      case .transport, .localAuthenticationUnavailable:
        if let offlineFallback { return offlineFallback }
      case .unauthenticated, .forbidden, .accountDenied:
        invalidateCachedIdentity(forWorkOSUserId: subject)
      default:
        break
      }
      throw error
    }
  }

  func invalidateCachedIdentity(forWorkOSUserId subject: String) {
    guard cachedIdentity?.workosUserId == subject else { return }
    cachedIdentity = nil
    defaults.removeObject(forKey: cacheKey)
  }
}
