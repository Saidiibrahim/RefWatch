import Foundation

struct AccountDeletionReceipt: Decodable, Equatable {
  let requestedAt: Date
}

struct BackendAccountDeletionService {
  private struct Request: Encodable {
    let appUserId: String
    let workosUserId: String
  }

  let client: BackendAPIClient
  let identity: AuthenticatedIdentity

  func submit() async throws -> AccountDeletionReceipt {
    let body = Request(appUserId: identity.appUserId, workosUserId: identity.workosUserId)
    do {
      return try await send(body)
    } catch BackendAPIError.transport {
      // The request may already be committed. Replay the same owner-bound request once.
      try Task.checkCancellation()
      return try await send(body)
    }
  }

  private func send(_ body: Request) async throws -> AccountDeletionReceipt {
    try await client.send(path: "/api/me/deletion-request", method: .post, body: body)
  }
}
