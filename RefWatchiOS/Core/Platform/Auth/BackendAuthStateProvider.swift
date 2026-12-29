import Combine
import Foundation
import RefWatchCore

/// Resolves the WorkOS subject to the app's internal user ID before exposing auth to repositories.
@MainActor
final class BackendAuthStateProvider: ObservableObject, @preconcurrency AuthStateProviding {
  enum ResolutionState: Equatable {
    case idle
    case loading
    case ready
    case signedOut
    case failed(message: String)
    case denied(BackendAccountDenial)
  }

  @Published private(set) var state: AuthState = .signedOut
  @Published private(set) var identity: AuthenticatedIdentity?
  @Published private(set) var resolutionState: ResolutionState = .idle

  private let workOSStateProvider: any AuthStateProviding
  private let identityProvider: any AuthenticatedIdentityProviding
  private var workOSStateSubscription: AnyCancellable?
  private var identityTask: Task<Void, Never>?
  private var resolutionGeneration = UUID()
  private var lastWorkOSUserId: String?
  private var lastPublishedWorkOSUserId: String?

  init(
    workOSStateProvider: any AuthStateProviding,
    identityProvider: any AuthenticatedIdentityProviding)
  {
    self.workOSStateProvider = workOSStateProvider
    self.identityProvider = identityProvider
    workOSStateSubscription = Publishers.CombineLatest(
      workOSStateProvider.statePublisher,
      workOSStateProvider.authStateResolvedPublisher)
      .sink { [weak self] workOSState, isResolved in
        self?.handle(workOSState: workOSState, isResolved: isResolved, forceRefresh: false)
      }
  }

  deinit {
    identityTask?.cancel()
  }

  var currentUserId: String? {
    guard case let .signedIn(userId, _, _) = state else { return nil }
    return userId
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
    Publishers.CombineLatest($state, $resolutionState)
      .compactMap { state, resolutionState -> AuthState? in
        switch resolutionState {
        case .ready:
          if case .signedIn = state { return state }
          return nil
        case .signedOut:
          return .signedOut
        case .idle, .loading, .failed, .denied:
          return nil
        }
      }
      .removeDuplicates()
      .eraseToAnyPublisher()
  }

  func retryIdentityResolution() {
    handle(
      workOSState: workOSStateProvider.state,
      isResolved: workOSStateProvider.isAuthStateResolved,
      forceRefresh: true)
  }

  func denyAccess(to deniedIdentity: AuthenticatedIdentity, reason: BackendAccountDenial) {
    guard identity == deniedIdentity,
          workOSStateProvider.currentUserId == deniedIdentity.workosUserId
    else { return }
    identityTask?.cancel()
    resolutionGeneration = UUID()
    identityProvider.invalidateCachedIdentity(forWorkOSUserId: deniedIdentity.workosUserId)
    identity = nil
    state = .signedOut
    resolutionState = .denied(reason)
  }

  private func handle(workOSState: AuthState, isResolved: Bool, forceRefresh: Bool) {
    identityTask?.cancel()
    resolutionGeneration = UUID()
    let generation = resolutionGeneration

    guard isResolved else { return }
    guard case let .signedIn(workosUserId, _, _) = workOSState else {
      let workosUserIdToInvalidate = identity?.workosUserId ?? lastWorkOSUserId
      identity = nil
      lastPublishedWorkOSUserId = nil
      state = .signedOut
      resolutionState = .signedOut
      if let workosUserIdToInvalidate {
        identityProvider.invalidateCachedIdentity(forWorkOSUserId: workosUserIdToInvalidate)
      }
      lastWorkOSUserId = nil
      return
    }

    if let previousWorkOSUserId = lastPublishedWorkOSUserId,
       previousWorkOSUserId != workosUserId
    {
      // End the previous account session before mounting the next account's stores.
      identity = nil
      lastPublishedWorkOSUserId = nil
      state = .signedOut
      resolutionState = .signedOut
      identityProvider.invalidateCachedIdentity(forWorkOSUserId: previousWorkOSUserId)
    }

    lastWorkOSUserId = workosUserId

    if forceRefresh == false, let identity, identity.workosUserId == workosUserId {
      publish(identity)
      return
    }

    identity = nil
    state = .signedOut
    resolutionState = .loading
    identityTask = Task { [weak self, identityProvider] in
      do {
        let resolved = try await identityProvider.authenticatedIdentity(
          forWorkOSUserId: workosUserId,
          forceRefresh: forceRefresh)
        guard Task.isCancelled == false,
              let self,
              self.resolutionGeneration == generation,
              self.workOSStateProvider.currentUserId == workosUserId
        else { return }
        guard resolved.workosUserId == workosUserId, UUID(uuidString: resolved.appUserId) != nil else {
          throw BackendAPIError.unauthenticated(message: "Backend identity does not match the WorkOS session.")
        }
        self.identity = resolved
        self.publish(resolved)
      } catch is CancellationError {
        return
      } catch {
        guard let self, self.resolutionGeneration == generation else { return }
        self.identity = nil
        self.state = .signedOut
        if case let BackendAPIError.accountDenied(reason) = error {
          self.resolutionState = .denied(reason)
        } else {
          self.resolutionState = .failed(
            message: "We couldn’t verify your RefWatch account. Check your connection and try again.")
        }
      }
    }
  }

  private func publish(_ identity: AuthenticatedIdentity) {
    lastPublishedWorkOSUserId = identity.workosUserId
    state = .signedIn(
      userId: identity.appUserId,
      email: identity.email,
      displayName: identity.displayName)
    resolutionState = .ready
  }
}
