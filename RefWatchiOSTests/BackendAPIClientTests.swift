import Combine
import XCTest
@testable import RefWatchiOS

@MainActor
final class BackendAPIClientTests: XCTestCase {
  private let firstIdentity = Data(#"""
    {
      "appUserId": "67d622c8-9976-4e8c-b47b-1883495e21a9",
      "workosUserId": "user_a",
      "email": null,
      "displayName": null
    }
    """#.utf8)
  private let environment = BackendEnvironment(
    baseURL: URL(string: "https://api.refwatch.test")!, workOSClientId: "client_UnitTest")

  func testDeleteMatch_onlyAcknowledgesTheExpectedMissingMatchResponse() async throws {
    let id = UUID()
    let missing = BackendTransportSpy(status: 404, body: Data(#"{"error":"not_found"}"#.utf8))
    try await BackendMatchRepositoryAPI(client: self.makeClient(transport: missing)).deleteMatch(id: id)
    XCTAssertEqual(missing.lastRequest?.httpMethod, "DELETE")
    XCTAssertEqual(missing.lastRequest?.url?.path, "/api/matches/\(id.uuidString)")

    for (status, code) in [(404, "unexpected_route"), (503, "not_found")] {
      let body = try JSONSerialization.data(withJSONObject: ["error": code])
      let transport = BackendTransportSpy(status: status, body: body)
      do {
        try await BackendMatchRepositoryAPI(client: self.makeClient(transport: transport)).deleteMatch(id: id)
        XCTFail("An unexpected response must leave the deletion pending")
      } catch {
        XCTAssertEqual(error as? BackendAPIError, .server(status: status, message: code))
      }
    }
  }

  func testCollectionUpload_whenReceiptNamesAnotherOwnerOrRow_rejectsIt() async throws {
    let id = UUID()
    let owner = UUID()
    for (received, account) in [(UUID(), owner), (id, UUID()), (id, owner)] {
      let body = try JSONSerialization.data(withJSONObject: [
        "id": received.uuidString, "owner_id": account.uuidString, "name": "Training pitch",
        "created_at": "2026-12-28T00:00:00.000Z", "updated_at": "2026-12-29T00:00:00.000Z",
      ])
      let client = BackendAPIClient(
        baseURL: environment.baseURL,
        tokenProvider: SessionTokenStub(token: "fixture"),
        transport: BackendTransportSpy(status: 200, body: body))
      let api = BackendVenueRepositoryAPI(client: client)
      do {
        _ = try await api.syncVenue(.init(
          id: id, ownerId: owner, name: "Training pitch", city: nil, country: nil, latitude: nil, longitude: nil))
        XCTAssertEqual(received, id)
        XCTAssertEqual(account, owner)
      } catch {
        XCTAssertEqual(error as? BackendAPIError, .invalidResponse)
        XCTAssertTrue(received != id || account != owner)
      }
    }
  }

  func testSend_whenAuthenticated_attachesBearerTokenAndDecodesResponse() async throws {
    let transport = BackendTransportSpy(
      status: 200,
      body: Data(#"""
        {
          "appUserId": "67d622c8-9976-4e8c-b47b-1883495e21a9",
          "workosUserId": "user_workos-not-a-uuid",
          "email": "ref@example.com",
          "displayName": "Ref"
        }
        """#.utf8))
    let client = BackendAPIClient(
      baseURL: URL(string: "https://api.refwatch.test")!,
      tokenProvider: SessionTokenStub(token: "workos-session-token"),
      transport: transport)

    let identity: AuthenticatedIdentity = try await client.send(path: "/api/me")

    XCTAssertEqual(identity.workosUserId, "user_workos-not-a-uuid")
    let recordedRequest = transport.lastRequest
    let request = try XCTUnwrap(recordedRequest)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer workos-session-token")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
  }

  func testSend_whenBackendReturns401_surfacesRejectedSessionWithoutServerText() async {
    let transport = BackendTransportSpy(
      status: 401,
      body: Data(#"{"message":"Session expired"}"#.utf8))
    let client = makeClient(transport: transport)

    do {
      let _: AuthenticatedIdentity = try await client.send(path: "/api/me")
      XCTFail("Expected request to fail")
    } catch {
      XCTAssertEqual(error as? BackendAPIError, .accountDenied(.sessionRejected))
    }
  }

  func testSend_whenBackendReturns403_surfacesForbidden() async {
    let transport = BackendTransportSpy(status: 403, body: Data())
    let client = makeClient(transport: transport)

    do {
      let _: AuthenticatedIdentity = try await client.send(path: "/api/me")
      XCTFail("Expected request to fail")
    } catch {
      XCTAssertEqual(error as? BackendAPIError, .forbidden(message: nil))
    }
  }

  func testSend_whenBackendReturns422_preservesValidationBody() async {
    let body = Data(#"{"message":"match_id is invalid","field":"match_id"}"#.utf8)
    let transport = BackendTransportSpy(status: 422, body: body)
    let client = makeClient(transport: transport)

    do {
      let _: AuthenticatedIdentity = try await client.send(path: "/api/me")
      XCTFail("Expected request to fail")
    } catch {
      XCTAssertEqual(
        error as? BackendAPIError,
        .validation(message: "match_id is invalid", details: body))
    }
  }

  func testSend_whenBackendReturns500_surfacesServerError() async {
    let transport = BackendTransportSpy(status: 500, body: Data())
    let client = makeClient(transport: transport)

    do {
      let _: AuthenticatedIdentity = try await client.send(path: "/api/me")
      XCTFail("Expected request to fail")
    } catch {
      XCTAssertEqual(error as? BackendAPIError, .server(status: 500, message: nil))
    }
  }

  func testIdentityProvider_whenWorkOSAccountChanges_doesNotReusePreviousIdentity() async throws {
    let first = self.firstIdentity
    let second = Data(#"""
      {
        "appUserId": "36fdd44e-f96e-48d4-ab20-bc12aec3d4f8",
        "workosUserId": "user_b",
        "email": null,
        "displayName": null
      }
      """#.utf8)
    let transport = BackendSequenceTransport(bodies: [first, first, second])
    let client = BackendAPIClient(
      baseURL: URL(string: "https://api.refwatch.test")!,
      tokenProvider: SessionTokenStub(token: "token"),
      transport: transport)
    let provider = BackendIdentityProvider(client: client, environment: environment)

    let firstIdentity = try await provider.authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)
    let cachedFirstIdentity = try await provider.authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)
    let secondIdentity = try await provider.authenticatedIdentity(forWorkOSUserId: "user_b", forceRefresh: false)

    XCTAssertEqual(firstIdentity.workosUserId, "user_a")
    XCTAssertEqual(cachedFirstIdentity, firstIdentity)
    XCTAssertEqual(secondIdentity.workosUserId, "user_b")
    XCTAssertEqual(transport.requestCount, 3)
  }

  func testIdentityProvider_whenOffline_usesPersistedMappingForSameWorkOSSubject() async throws {
    let suiteName = "BackendIdentityProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let identityBody = self.firstIdentity
    let onlineClient = BackendAPIClient(
      baseURL: URL(string: "https://api.refwatch.test")!,
      tokenProvider: SessionTokenStub(token: "token"),
      transport: BackendTransportSpy(status: 200, body: identityBody))
    let onlineProvider = BackendIdentityProvider(client: onlineClient, environment: environment, defaults: defaults)
    let expected = try await onlineProvider.authenticatedIdentity(
      forWorkOSUserId: "user_a",
      forceRefresh: false)

    let offlineClient = BackendAPIClient(
      baseURL: URL(string: "https://api.refwatch.test")!,
      tokenProvider: SessionTokenStub(token: "token"),
      transport: FailingBackendTransport())
    let restoredProvider = BackendIdentityProvider(client: offlineClient, environment: environment, defaults: defaults)
    let restored = try await restoredProvider.authenticatedIdentity(
      forWorkOSUserId: "user_a",
      forceRefresh: false)

    XCTAssertEqual(restored, expected)
  }

  func testIdentityProvider_whenTokenUnavailableOffline_usesPersistedMappingForSameWorkOSSubject() async throws {
    let suiteName = "BackendIdentityProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let expected = AuthenticatedIdentity(
      workosUserId: "user_a",
      appUserId: "67d622c8-9976-4e8c-b47b-1883495e21a9",
      email: nil,
      displayName: nil)
    defaults.set(try JSONEncoder().encode(expected), forKey: environment.identityCacheKey)
    let client = BackendAPIClient(
      baseURL: URL(string: "https://api.refwatch.test")!,
      tokenProvider: FailingSessionTokenStub(),
      transport: FailingBackendTransport())

    let restored = try await BackendIdentityProvider(client: client, environment: environment, defaults: defaults)
      .authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)

    XCTAssertEqual(restored, expected)
  }

  func testIdentityProvider_whenInvalidated_removesPersistedMapping() async throws {
    let suiteName = "BackendIdentityProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let identityBody = self.firstIdentity
    let provider = BackendIdentityProvider(
      client: BackendAPIClient(
        baseURL: URL(string: "https://api.refwatch.test")!,
        tokenProvider: SessionTokenStub(token: "token"),
        transport: BackendTransportSpy(status: 200, body: identityBody)),
      environment: environment,
      defaults: defaults)
    _ = try await provider.authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)

    provider.invalidateCachedIdentity(forWorkOSUserId: "user_a")

    XCTAssertNil(defaults.data(forKey: environment.identityCacheKey))
  }

  func testIdentityProvider_whenClientOrBackendChanges_doesNotUseAnOfflineMapping() async throws {
    let suiteName = "BackendIdentityProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let identityBody = Data(#"{"appUserId":"67d622c8-9976-4e8c-b47b-1883495e21a9","workosUserId":"user_a"}"#.utf8)
    let online = BackendAPIClient(
      baseURL: environment.baseURL,
      tokenProvider: SessionTokenStub(token: "token"),
      transport: BackendTransportSpy(status: 200, body: identityBody))
    let provider = BackendIdentityProvider(client: online, environment: environment, defaults: defaults)
    _ = try await provider.authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)

    let otherEnvironments = [
      BackendEnvironment(baseURL: environment.baseURL, workOSClientId: "client_Other"),
      BackendEnvironment(baseURL: URL(string: "https://staging.refwatch.test")!, workOSClientId: environment.workOSClientId),
    ]
    for other in otherEnvironments {
      let offline = BackendAPIClient(
        baseURL: other.baseURL,
        tokenProvider: SessionTokenStub(token: "token"),
        transport: FailingBackendTransport())
      let otherProvider = BackendIdentityProvider(client: offline, environment: other, defaults: defaults)
      do {
        _ = try await otherProvider.authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)
        XCTFail("Unexpected cross-environment mapping")
      } catch BackendAPIError.transport {
        continue
      }
    }
  }

  func testColdLaunch_whenTheServerRejectsTheSavedSession_requiresReauthentication() async throws {
    let suite = "ColdLaunchTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let account = AuthenticatedIdentity(
      workosUserId: "user_a", appUserId: UUID().uuidString, email: nil, displayName: nil)
    defaults.set(try JSONEncoder().encode(account), forKey: environment.identityCacheKey)
    let controller = WorkOSAuthController.previewSignedIn(userId: account.workosUserId)
    let client = BackendAPIClient(
      baseURL: environment.baseURL,
      tokenProvider: controller,
      transport: BackendTransportSpy(status: 401, body: Data()))
    let resolver = BackendIdentityProvider(client: client, environment: environment, defaults: defaults)
    let state = BackendAuthStateProvider(workOSStateProvider: controller, identityProvider: resolver)
    let denied = expectation(description: "The rejected session cannot use the offline account")
    let subscription = state.$resolutionState.sink {
      if $0 == .denied(.sessionRejected) { denied.fulfill() }
    }
    defer { subscription.cancel() }
    await fulfillment(of: [denied], timeout: 2)
    XCTAssertNil(state.currentUserId)
    XCTAssertNil(defaults.data(forKey: environment.identityCacheKey))
  }

  func testIdentityProvider_whenAPIRejectsSession_neverUsesOrKeepsCachedMapping() async throws {
    let suiteName = "BackendIdentityProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let previous = AuthenticatedIdentity(
      workosUserId: "user_a",
      appUserId: "67d622c8-9976-4e8c-b47b-1883495e21a9",
      email: nil,
      displayName: nil)
    defaults.set(try JSONEncoder().encode(previous), forKey: environment.identityCacheKey)
    let client = BackendAPIClient(
      baseURL: environment.baseURL,
      tokenProvider: SessionTokenStub(token: "token"),
      transport: BackendTransportSpy(status: 403, body: Data()))
    let provider = BackendIdentityProvider(client: client, environment: environment, defaults: defaults)

    do {
      _ = try await provider.authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)
      XCTFail("Rejected accounts cannot restore cached identity")
    } catch BackendAPIError.forbidden {
      XCTAssertNil(defaults.data(forKey: environment.identityCacheKey))
    }
  }

  func testIdentityProvider_whenOnlyLegacyMappingExists_doesNotReuseIt() async throws {
    let suiteName = "BackendIdentityProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let legacy = Data(#"{"appUserId":"67d622c8-9976-4e8c-b47b-1883495e21a9","clerkUserId":"user_a"}"#.utf8)
    defaults.set(legacy, forKey: "RefWatch.backendIdentity.v1")
    let client = BackendAPIClient(
      baseURL: environment.baseURL,
      tokenProvider: SessionTokenStub(token: "token"),
      transport: FailingBackendTransport())
    let provider = BackendIdentityProvider(client: client, environment: environment, defaults: defaults)

    do {
      _ = try await provider.authenticatedIdentity(forWorkOSUserId: "user_a", forceRefresh: false)
      XCTFail("Legacy mapping must not resolve a WorkOS identity")
    } catch BackendAPIError.transport {
      XCTAssertEqual(defaults.data(forKey: "RefWatch.backendIdentity.v1"), legacy)
    }
  }

  func testReferenceCatalogTeams_usesAuthenticatedBackendContract() async throws {
    let body = Data(#"""
      [
        {
          "id": "5b111111-1111-4111-8111-111111111111",
          "reference_key": "sa-kaizer-chiefs",
          "name": "Kaizer Chiefs",
          "short_name": "CHI",
          "competition_code": "PSL",
          "competition_name": "Premier Soccer League",
          "season_year": 2026
        }
      ]
      """#.utf8)
    let transport = BackendTransportSpy(status: 200, body: body)
    let client = makeClient(transport: transport)

    let teams = try await BackendReferenceCatalogService(client: client)
      .fetchReferenceTeams(seasonYear: 2026)

    XCTAssertEqual(teams.count, 1)
    XCTAssertEqual(teams.first?.referenceKey, "sa-kaizer-chiefs")
    XCTAssertEqual(teams.first?.competitionCode, "PSL")
    let recordedRequest = transport.lastRequest
    let request = try XCTUnwrap(recordedRequest)
    XCTAssertEqual(request.url?.path, "/api/reference-catalog/teams")
    XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems,
                   [URLQueryItem(name: "seasonYear", value: "2026")])
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
  }

  func testReferenceCatalogCompetitions_decodesBackendContract() async throws {
    let body = Data(#"""
      [
        {
          "id": "4a111111-1111-4111-8111-111111111111",
          "code": "PSL",
          "name": "Premier Soccer League",
          "season_year": 2026
        }
      ]
      """#.utf8)
    let transport = BackendTransportSpy(status: 200, body: body)

    let competitions = try await BackendReferenceCatalogService(client: makeClient(transport: transport))
      .fetchReferenceCompetitions(seasonYear: 2026)

    XCTAssertEqual(
      competitions,
      [ReferenceCompetitionOption(
        id: UUID(uuidString: "4a111111-1111-4111-8111-111111111111")!,
        code: "PSL",
        name: "Premier Soccer League")])
  }

  private func makeClient(transport: BackendTransportSpy) -> BackendAPIClient {
    BackendAPIClient(
      baseURL: URL(string: "https://api.refwatch.test")!,
      tokenProvider: SessionTokenStub(token: "token"),
      transport: transport)
  }
}

@MainActor
private final class BackendSequenceTransport: BackendHTTPTransport {
  private let bodies: [Data]
  private(set) var requestCount = 0

  init(bodies: [Data]) {
    self.bodies = bodies
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let index = min(requestCount, bodies.count - 1)
    requestCount += 1
    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: 200,
      httpVersion: nil,
      headerFields: nil)!
    return (bodies[index], response)
  }

  func stream(for request: URLRequest) async throws -> BackendHTTPStream {
    throw BackendAPIError.transport(message: "Streaming is not used by this test.")
  }
}

@MainActor
private final class FailingBackendTransport: BackendHTTPTransport {
  func data(for _: URLRequest) async throws -> (Data, URLResponse) {
    throw URLError(.notConnectedToInternet)
  }

  func stream(for _: URLRequest) async throws -> BackendHTTPStream {
    throw URLError(.notConnectedToInternet)
  }
}

@MainActor
private struct SessionTokenStub: SessionTokenProviding {
  let token: String

  func sessionToken() async throws -> String { token }
}

@MainActor
private struct FailingSessionTokenStub: SessionTokenProviding {
  func sessionToken() async throws -> String { throw WorkOSAuthError.temporarilyUnavailable }
}

@MainActor
private final class BackendTransportSpy: BackendHTTPTransport {
  let status: Int
  let body: Data
  private(set) var lastRequest: URLRequest?

  init(status: Int, body: Data) {
    self.status = status
    self.body = body
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    lastRequest = request
    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: status,
      httpVersion: nil,
      headerFields: nil)!
    return (body, response)
  }

  func stream(for request: URLRequest) async throws -> BackendHTTPStream {
    throw BackendAPIError.transport(message: "Streaming is not used by this test.")
  }
}
