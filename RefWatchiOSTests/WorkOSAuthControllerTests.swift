import Combine
import RefWatchCore
import WorkOSAuthKit
import XCTest
@testable import RefWatchiOS

@MainActor
final class WorkOSAuthControllerTests: XCTestCase {
  func testSignIn_opensHostedAuthKitWithPKCEAndTheRegisteredCallback() async throws {
    let pending = InMemoryPKCEStateStore()
    let adapter = WorkOSSDKAuthAdapter(clientId: "client_UnitTest", stateStore: pending)
    let url = try await adapter.authorizationURL()
    let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    func field(_ name: String) -> String? {
      query.first { $0.name == name }?.value
    }
    XCTAssertEqual(url.scheme, "https")
    XCTAssertEqual(url.host, "api.workos.com")
    XCTAssertEqual(url.path, "/user_management/authorize")
    XCTAssertEqual(field("client_id"), "client_UnitTest")
    XCTAssertEqual(field("provider"), "authkit")
    XCTAssertEqual(field("redirect_uri"), "ai.ibby.refwatch://auth/callback")
    XCTAssertEqual(field("response_type"), "code")
    XCTAssertEqual(field("code_challenge_method"), "S256")
    XCTAssertTrue(field("code_challenge")?.isEmpty == false)
    let stored = try await pending.load()
    XCTAssertTrue(stored != nil && stored?.state == field("state"))
    XCTAssertNil(field("code_verifier"))
    XCTAssertNil(field("client_secret"))
  }

  func testRestore_whenStoredSessionExists_preservesWorkOSSubject() async throws {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)

    await controller.restoreSessionIfAvailable()

    XCTAssertTrue(controller.isAuthStateResolved)
    XCTAssertEqual(controller.currentUserId, "user_a")
    let token = try await controller.sessionToken()
    XCTAssertEqual(token, "token-user_a")
  }

  func testRestore_whenKeychainIsUnavailable_preservesUnresolvedStateUntilRetry() async {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    adapter.restoreError = WorkOSAuthError.restoreFailed
    let controller = WorkOSAuthController(adapter: adapter)

    await controller.restoreSessionIfAvailable()
    XCTAssertFalse(controller.isAuthStateResolved)
    XCTAssertEqual(controller.lastError, .restoreFailed)

    adapter.restoreError = nil
    await controller.restoreSessionIfAvailable()
    XCTAssertEqual(controller.currentUserId, "user_a")
    XCTAssertNil(controller.lastError)
  }

  func testSignIn_whenUserCancels_leavesSessionSignedOut() async {
    let adapter = WorkOSAuthAdapterStub()
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    adapter.signInError = WorkOSAuthError.canceled

    await controller.signIn()

    XCTAssertEqual(controller.state, .signedOut)
    XCTAssertNil(controller.lastError)
  }

  func testSignIn_whenOfflineThenConnected_allowsManualRetry() async {
    let adapter = WorkOSAuthAdapterStub()
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    adapter.signInError = WorkOSAuthError.temporarilyUnavailable
    await controller.signIn()
    XCTAssertEqual(controller.lastError, .temporarilyUnavailable)
    XCTAssertFalse(controller.isPerformingAction)
    XCTAssertEqual(controller.state, .signedOut)
    adapter.signInError = nil
    adapter.user = "user_Referee"
    await controller.signIn()
    XCTAssertNil(controller.lastError)
    XCTAssertEqual(controller.currentUserId, "user_Referee")
  }

  func testSignIn_whenCancellationFollowsFailure_clearsTheStaleError() async {
    let adapter = WorkOSAuthAdapterStub()
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    adapter.signInError = WorkOSAuthError.signInFailed
    await controller.signIn()
    XCTAssertNotNil(controller.lastError)
    adapter.signInError = WorkOSAuthError.canceled
    await controller.signIn()
    XCTAssertFalse(controller.isPerformingAction)
    XCTAssertNil(controller.lastError)
    XCTAssertFalse(controller.isSignedIn)
  }

  func testCallback_whenURLDoesNotMatchRegistration_ignoresIt() async throws {
    let adapter = WorkOSAuthAdapterStub()
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    let wrongCallbacks = [
      "https://auth/callback?code=fake",
      "ai.ibby.refwatch://another/callback?code=fake",
      "ai.ibby.refwatch://auth/elsewhere?code=fake",
      "ai.ibby.refwatch://auth/callback?code=fake&state=present#fragment",
      "ai.ibby.refwatch://auth/callback?code=fake",
      "ai.ibby.refwatch://auth/callback?code=fake&state=present&state=duplicate",
      "ai.ibby.refwatch://auth/callback?code=fake&error=denied&state=present",
      "ai.ibby.refwatch://auth/callback?code=fake&code=duplicate&state=present",
    ]
    for callback in wrongCallbacks {
      try await controller.handleCallback(XCTUnwrap(URL(string: callback)))
    }
    XCTAssertEqual(adapter.callbackCount, 0)
    XCTAssertEqual(controller.state, .signedOut)

    adapter.user = "user_a"
    try await controller
      .handleCallback(XCTUnwrap(URL(string: WorkOSSDKAuthAdapter.callbackURI + "?code=fake&state=test")))
    XCTAssertEqual(adapter.callbackCount, 1)
    XCTAssertEqual(controller.currentUserId, "user_a")
  }

  func testToken_whenRefreshIsTransient_keepsTheCurrentAccount() async {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    adapter.tokenError = WorkOSAuthError.temporarilyUnavailable

    do {
      _ = try await controller.sessionToken()
      XCTFail("Expected refresh failure")
    } catch {
      XCTAssertEqual(error as? WorkOSAuthError, .temporarilyUnavailable)
    }
    XCTAssertEqual(controller.currentUserId, "user_a")
  }

  func testToken_whenRefreshEndsSession_revokesAccountAccess() async {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    let access = AccountSessionAccess(identity: Self.identity("user_a"), controller: controller)
    adapter.tokenError = WorkOSAuthError.signedOut

    do {
      _ = try await access.sessionToken()
      XCTFail("Expected expired session")
    } catch {
      XCTAssertEqual(error as? WorkOSAuthError, .signedOut)
    }
    XCTAssertEqual(controller.state, .signedOut)
    XCTAssertNil(access.currentUserId)
  }

  func testAccountAccess_whenSignOutAndSignInAgain_invalidatesTheOldGeneration() async throws {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    let firstAccess = AccountSessionAccess(identity: Self.identity("user_a"), controller: controller)
    XCTAssertEqual(firstAccess.currentUserId, Self.identity("user_a").appUserId)

    try await controller.signOut()
    adapter.user = "user_a"
    await controller.signIn()

    XCTAssertNil(firstAccess.currentUserId)
    XCTAssertThrowsError(try firstAccess.assertCurrentSession())
    let secondAccess = AccountSessionAccess(identity: Self.identity("user_a"), controller: controller)
    let token = try await secondAccess.sessionToken()
    XCTAssertEqual(token, "token-user_a")
  }

  func testAccountAccess_whenTokenReturnsAfterAccountSwitch_rejectsIt() async throws {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    let access = AccountSessionAccess(identity: Self.identity("user_a"), controller: controller)
    let tokenRequested = expectation(description: "Account A token requested")
    adapter.onTokenRequest = {
      tokenRequested.fulfill()
      return await adapter.waitForToken()
    }
    let task = Task { try await access.sessionToken() }
    await fulfillment(of: [tokenRequested], timeout: 2)

    try await controller.signOut()
    adapter.user = "user_b"
    await controller.signIn()
    adapter.finishToken("token-user_b")

    do {
      _ = try await task.value
      XCTFail("The old account accepted the returned token")
    } catch {
      XCTAssertEqual(error as? WorkOSAuthError, .signedOut)
    }
    XCTAssertEqual(controller.currentUserId, "user_b")
  }

  func testOldSession_whenIts401ArrivesAfterAccountSwitch_cannotRevokeTheNewAccount() async throws {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)
    await controller.restoreSessionIfAvailable()
    var receivedDenials: [BackendAccountDenial] = []
    let access = AccountSessionAccess(
      identity: Self.identity("user_a"),
      controller: controller,
      onAccountDenial: { receivedDenials.append($0) })
    let requestStarted = expectation(description: "Account A has sent a request")
    let transport = DelayedUnauthorizedTransport(requestStarted: requestStarted)
    let client = try BackendAPIClient(
      baseURL: XCTUnwrap(URL(string: "https://api.refwatch.test")), tokenProvider: access, transport: transport)
    let request = Task { try await client.sendWithoutResponse(path: "/api/matches", method: .post) }
    await fulfillment(of: [requestStarted], timeout: 2)

    try await controller.signOut()
    adapter.user = "user_b"
    await controller.signIn()
    let newAccess = AccountSessionAccess(identity: Self.identity("user_b"), controller: controller)
    transport.reject()

    do {
      try await request.value
      XCTFail("Expected the stale request to fail")
    } catch BackendAPIError.unauthenticated {
      XCTAssertTrue(receivedDenials.isEmpty)
      XCTAssertTrue(newAccess.isCurrent)
      XCTAssertEqual(controller.currentUserId, "user_b")
    }
  }

  func testIdentity_whenAccountChanges_releasesAThenPublishesB() async throws {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)
    let identities = IdentityProviderStub()
    let provider = BackendAuthStateProvider(workOSStateProvider: controller, identityProvider: identities)
    var published: [AuthState] = []
    let aReady = expectation(description: "Account A ready")
    let bReady = expectation(description: "Account B ready")
    let subscription = provider.statePublisher.sink { state in
      published.append(state)
      if case let .signedIn(userId, _, _) = state {
        if userId == Self.identity("user_a").appUserId {
          aReady.fulfill()
        }
        if userId == Self.identity("user_b").appUserId {
          bReady.fulfill()
        }
      }
    }
    defer { subscription.cancel() }
    XCTAssertTrue(published.isEmpty)

    await controller.restoreSessionIfAvailable()
    await fulfillment(of: [aReady], timeout: 2)
    try await controller.signOut()
    adapter.user = "user_b"
    await controller.signIn()
    await fulfillment(of: [bReady], timeout: 2)

    XCTAssertEqual(published, [
      .signedIn(userId: Self.identity("user_a").appUserId, email: nil, displayName: nil),
      .signedOut,
      .signedIn(userId: Self.identity("user_b").appUserId, email: nil, displayName: nil),
    ])
    XCTAssertEqual(identities.invalidated, ["user_a"])
  }

  func testIdentity_whenProviderReturnsAnotherSubject_neverPublishesAnOwner() async {
    let adapter = WorkOSAuthAdapterStub(user: "user_a")
    let controller = WorkOSAuthController(adapter: adapter)
    let identities = IdentityProviderStub()
    identities.overrideSubject = "user_b"
    let provider = BackendAuthStateProvider(workOSStateProvider: controller, identityProvider: identities)
    let failed = expectation(description: "Mismatched identity rejected")
    let subscription = provider.$resolutionState.sink {
      if case .failed = $0 {
        failed.fulfill()
      }
    }
    defer { subscription.cancel() }

    await controller.restoreSessionIfAvailable()
    await fulfillment(of: [failed], timeout: 2)

    XCTAssertNil(provider.currentUserId)
    XCTAssertNil(provider.identity)
  }

  fileprivate static func identity(_ subject: String) -> AuthenticatedIdentity {
    AuthenticatedIdentity(
      workosUserId: subject,
      appUserId: subject == "user_a" ? "67d622c8-9976-4e8c-b47b-1883495e21a9" : "0b09fead-9d78-47ea-8cd9-2e4cd02533f7",
      email: nil,
      displayName: nil)
  }
}

@MainActor
private final class WorkOSAuthAdapterStub: WorkOSAuthAdapting {
  var user: String?
  var restoreError: Error?
  var signInError: Error?
  var tokenError: Error?
  private(set) var callbackCount = 0
  var onTokenRequest: (() async -> String)?
  private var tokenContinuation: CheckedContinuation<String, Never>?

  init(user: String? = nil) {
    self.user = user
  }

  func restoreUser() async throws -> WorkOSUserSnapshot? {
    if let restoreError {
      throw restoreError
    }
    return self.user.map { WorkOSUserSnapshot(id: $0, email: nil, displayName: nil) }
  }

  func signIn() async throws -> WorkOSUserSnapshot {
    if let signInError {
      throw signInError
    }
    let snapshot = try await restoreUser()
    return try XCTUnwrap(snapshot)
  }

  func completeSignIn(callbackURL: URL) async throws -> WorkOSUserSnapshot {
    self.callbackCount += 1
    return try await self.signIn()
  }

  func sessionToken(forWorkOSUserId subject: String) async throws -> String {
    if let tokenError {
      throw tokenError
    }
    if let onTokenRequest {
      return await onTokenRequest()
    }
    return "token-\(subject)"
  }

  func waitForToken() async -> String {
    await withCheckedContinuation { self.tokenContinuation = $0 }
  }

  func finishToken(_ token: String) {
    self.tokenContinuation?.resume(returning: token)
    self.tokenContinuation = nil
    self.onTokenRequest = nil
  }

  func signOut() async throws {
    self.user = nil
  }
}

@MainActor
private final class IdentityProviderStub: AuthenticatedIdentityProviding {
  private(set) var invalidated: [String] = []
  var overrideSubject: String?

  func authenticatedIdentity(
    forWorkOSUserId subject: String,
    forceRefresh _: Bool) async throws -> AuthenticatedIdentity
  {
    WorkOSAuthControllerTests.identity(self.overrideSubject ?? subject)
  }

  func invalidateCachedIdentity(forWorkOSUserId subject: String) {
    self.invalidated.append(subject)
  }
}

@MainActor
private final class DelayedUnauthorizedTransport: BackendHTTPTransport {
  private let requestStarted: XCTestExpectation
  private var pending: CheckedContinuation<Void, Never>?

  init(requestStarted: XCTestExpectation) {
    self.requestStarted = requestStarted
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    await withCheckedContinuation {
      self.pending = $0
      self.requestStarted.fulfill()
    }
    return (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
  }

  func stream(for request: URLRequest) async throws -> BackendHTTPStream {
    throw URLError(.unsupportedURL)
  }

  func reject() {
    self.pending?.resume()
    self.pending = nil
  }
}
