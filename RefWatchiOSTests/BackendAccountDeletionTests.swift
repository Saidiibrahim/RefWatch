import Combine
import Foundation
import XCTest
@testable import RefWatchiOS

@MainActor
final class BackendAccountDeletionTests: XCTestCase {
  private let identity = AuthenticatedIdentity(
    workosUserId: "user_deletion_test",
    appUserId: "67d622c8-9976-4e8c-b47b-1883495e21a9",
    email: nil,
    displayName: nil)
  private let environment = BackendEnvironment(
    baseURL: URL(string: "https://api.refwatch.test")!, workOSClientId: "client_DeletionTest")
  private let date = "2026-12-29T01:02:03.456Z"

  func testSubmit_whenFirstResponseIsLost_replaysTheSameOwnerRequestAndReturnsReceipt() async throws {
    let auth = WorkOSAuthController.previewSignedIn(userId: self.identity.workosUserId)
    let access = AccountSessionAccess(identity: identity, controller: auth)
    let transport = DeletionTransport([
      .failure(URLError(.networkConnectionLost)),
      .success((202, Data(#"{"requestedAt":"2026-12-29T01:02:03.456Z"}"#.utf8))),
    ])
    let client = BackendAPIClient(baseURL: environment.baseURL, tokenProvider: access, transport: transport)

    let receipt = try await BackendAccountDeletionService(client: client, identity: identity).submit()

    XCTAssertEqual(receipt.requestedAt, self.parsedDate)
    XCTAssertEqual(transport.requests.count, 2)
    for request in transport.requests {
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.url?.path, "/api/me/deletion-request")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer preview-session-token")
      let json = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
      XCTAssertEqual(json as? [String: String], [
        "appUserId": self.identity.appUserId,
        "workosUserId": self.identity.workosUserId,
      ])
    }
  }

  func testSubmit_whenSettingsSessionIsStale_doesNotSendARequest() async {
    let auth = WorkOSAuthController.previewSignedIn(userId: self.identity.workosUserId)
    let access = AccountSessionAccess(identity: identity, controller: auth)
    let transport = DeletionTransport([])
    let client = BackendAPIClient(baseURL: environment.baseURL, tokenProvider: access, transport: transport)
    access.revoke()

    do {
      _ = try await BackendAccountDeletionService(client: client, identity: self.identity).submit()
      XCTFail("A stale settings screen must not send a deletion request")
    } catch BackendAPIError.unauthenticated {
      XCTAssertTrue(transport.requests.isEmpty)
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  func testPendingDeletion_whenWarmAccountReceivesDenial_revokesAccessAndClearsOfflineMapping() async throws {
    let suiteName = "BackendAccountDeletionTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let auth = WorkOSAuthController.previewSignedIn(userId: self.identity.workosUserId)
    let initial = try DeletionTransport([.success((200, JSONEncoder().encode(self.identity)))])
    let identityClient = BackendAPIClient(baseURL: environment.baseURL, tokenProvider: auth, transport: initial)
    let identityProvider = BackendIdentityProvider(client: identityClient, environment: environment, defaults: defaults)
    let backendAuth = BackendAuthStateProvider(workOSStateProvider: auth, identityProvider: identityProvider)
    let ready = expectation(description: "Verified app account")
    let subscription = backendAuth.$resolutionState.sink {
      if $0 == .ready {
        ready.fulfill()
      }
    }
    defer { subscription.cancel() }
    await fulfillment(of: [ready], timeout: 2)
    XCTAssertNotNil(defaults.data(forKey: self.environment.identityCacheKey))

    let transport = DeletionTransport([
      .success((403, Data(#"{"error":"forbidden_reference"}"#.utf8))),
      .success((403, Data(#"{"error":"account_deletion_pending","requestedAt":"2026-12-29T01:02:03.456Z"}"#.utf8))),
    ])
    let access = AccountSessionAccess(identity: identity, controller: auth, onAccountDenial: { reason in
      backendAuth.denyAccess(to: self.identity, reason: reason)
    })
    let client = BackendAPIClient(baseURL: environment.baseURL, tokenProvider: access, transport: transport)

    do {
      try await client.sendWithoutResponse(path: "/api/example", method: .put)
      XCTFail("Expected a forbidden reference")
    } catch BackendAPIError.forbidden {
      XCTAssertTrue(access.isCurrent)
      XCTAssertNotNil(defaults.data(forKey: self.environment.identityCacheKey))
    }

    do {
      _ = try await client.stream(path: "/api/assistant")
      XCTFail("Expected a deletion denial with receipt")
    } catch let BackendAPIError.accountDenied(reason) {
      XCTAssertEqual(reason, .deletionPending(requestedAt: parsedDate))
      XCTAssertEqual(backendAuth.resolutionState, .denied(reason))
      XCTAssertFalse(access.isCurrent)
    }
    XCTAssertNil(defaults.data(forKey: self.environment.identityCacheKey))

    let offlineClient = BackendAPIClient(
      baseURL: environment.baseURL,
      tokenProvider: auth,
      transport: DeletionTransport([.failure(URLError(.notConnectedToInternet))]))
    let offlineIdentity = BackendIdentityProvider(client: offlineClient, environment: environment, defaults: defaults)
    do {
      _ = try await offlineIdentity.authenticatedIdentity(
        forWorkOSUserId: self.identity.workosUserId,
        forceRefresh: false)
      XCTFail("A denied account must not recover an offline owner mapping")
    } catch BackendAPIError.transport {
      XCTAssertNil(backendAuth.currentUserId)
    }
  }

  func testWarmAccount_whenServerRejectsTheBearer_revokesAndInvalidatesIdentity() async throws {
    let suiteName = "BackendAuthRejectionTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let auth = WorkOSAuthController.previewSignedIn(userId: self.identity.workosUserId)
    let initial = try DeletionTransport([.success((200, JSONEncoder().encode(self.identity)))])
    let identityClient = BackendAPIClient(baseURL: environment.baseURL, tokenProvider: auth, transport: initial)
    let identityProvider = BackendIdentityProvider(client: identityClient, environment: environment, defaults: defaults)
    let backendAuth = BackendAuthStateProvider(workOSStateProvider: auth, identityProvider: identityProvider)
    let ready = expectation(description: "Current identity is ready")
    let subscription = backendAuth.$resolutionState.sink {
      if $0 == .ready {
        ready.fulfill()
      }
    }
    defer { subscription.cancel() }
    await fulfillment(of: [ready], timeout: 2)

    let transport = DeletionTransport([.success((503, Data())), .success((401, Data()))])
    let access = AccountSessionAccess(identity: identity, controller: auth, onAccountDenial: { reason in
      backendAuth.denyAccess(to: self.identity, reason: reason)
    })
    let client = BackendAPIClient(baseURL: environment.baseURL, tokenProvider: access, transport: transport)
    do {
      try await client.sendWithoutResponse(path: "/api/matches", method: .post)
      XCTFail("Expected a temporary service failure")
    } catch BackendAPIError.server(status: 503, message: nil) {
      XCTAssertTrue(access.isCurrent)
      XCTAssertNotNil(defaults.data(forKey: self.environment.identityCacheKey))
    }

    do {
      try await client.sendWithoutResponse(path: "/api/matches", method: .post)
      XCTFail("Expected the API to reject the session")
    } catch BackendAPIError.accountDenied(.sessionRejected) {
      XCTAssertFalse(access.isCurrent)
      XCTAssertEqual(backendAuth.resolutionState, .denied(.sessionRejected))
      XCTAssertNil(defaults.data(forKey: self.environment.identityCacheKey))
      XCTAssertEqual(transport.requests.count, 2, "The rejected mutation must not be replayed automatically")
    }
  }

  private var parsedDate: Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: self.date)
  }
}

@MainActor
private final class DeletionTransport: BackendHTTPTransport {
  private var results: [Result<(Int, Data), Error>]
  private(set) var requests: [URLRequest] = []

  init(_ results: [Result<(Int, Data), Error>]) {
    self.results = results
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    self.requests.append(request)
    guard !self.results.isEmpty else { throw URLError(.unsupportedURL) }
    let (status, data) = try results.removeFirst().get()
    return (
      data,
      HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }

  func stream(for request: URLRequest) async throws -> BackendHTTPStream {
    let (body, response) = try await data(for: request)
    let http = try XCTUnwrap(response as? HTTPURLResponse)
    return BackendHTTPStream(response: http, bytes: AsyncThrowingStream {
      $0.yield(body)
      $0.finish()
    })
  }
}
