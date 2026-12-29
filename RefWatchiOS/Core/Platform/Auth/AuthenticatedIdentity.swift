import Foundation

/// Resolves a WorkOS subject into the internal UUID that owns RefWatch data.
struct AuthenticatedIdentity: Codable, Equatable, Sendable {
  let workosUserId: String
  let appUserId: String
  let email: String?
  let displayName: String?
}

@MainActor
protocol AuthenticatedIdentityProviding {
  func authenticatedIdentity(
    forWorkOSUserId subject: String,
    forceRefresh: Bool) async throws -> AuthenticatedIdentity
  func invalidateCachedIdentity(forWorkOSUserId subject: String)
}

extension AuthenticatedIdentityProviding {
  func invalidateCachedIdentity(forWorkOSUserId _: String) {}
}
