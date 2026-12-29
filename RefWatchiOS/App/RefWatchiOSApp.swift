import Combine
import OSLog
import RefWatchCore
import SwiftUI

@main
@MainActor
struct RefWatchiOSApp: App {
  @StateObject private var router = AppRouter()
  @StateObject private var themeManager = ThemeManager()
  @StateObject private var authController: WorkOSAuthController
  @State private var requiresSignInAgain = false
  @StateObject private var backendAuth: BackendAuthStateProvider
  @State private var accountStack: IOSAccountStack?
  @State private var storageUnavailable = false
  @State private var deletionNotice: DeletionNotice?
  @Environment(\.scenePhase) private var scenePhase
  private let environment: BackendEnvironment?
  private let usesTestShell: Bool

  private struct DeletionNotice {
    let requestedAt: Date?
  }

  init() {
    usesTestShell = TestEnvironment.isRunningUnitTests || TestEnvironment.launchesUITestShell
    let auth: WorkOSAuthController
    let identityProvider: any AuthenticatedIdentityProviding
    if usesTestShell {
      environment = nil
      auth = TestEnvironment.launchesSignedInUITestShell
        ? WorkOSAuthController.previewSignedIn(email: "ui-tests@example.com", displayName: "UI Tests")
        : WorkOSAuthController.previewSignedOut()
      identityProvider = UnavailableIdentityProvider()
      if TestEnvironment.launchesSignedInUITestShell {
        let stack = try? IOSAccountStack(testAuth: auth)
        _accountStack = State(initialValue: stack)
        BackendServiceRegistry.referenceCatalog = stack?.referenceCatalog
      }
    } else if let config = try? BackendEnvironment.load() {
      environment = config
      auth = WorkOSAuthController(adapter: WorkOSSDKAuthAdapter(clientId: config.workOSClientId))
      let client = BackendAPIClient(baseURL: config.baseURL, tokenProvider: auth)
      identityProvider = BackendIdentityProvider(client: client, environment: config)
    } else {
      environment = nil
      auth = WorkOSAuthController.previewSignedOut()
      identityProvider = UnavailableIdentityProvider()
    }
    _authController = StateObject(wrappedValue: auth)
    _backendAuth = StateObject(wrappedValue: BackendAuthStateProvider(
      workOSStateProvider: auth, identityProvider: identityProvider))
  }

  var body: some Scene {
    WindowGroup {
      if TestEnvironment.isRunningUnitTests {
        Color.clear.accessibilityIdentifier("UnitTestHost")
      } else {
        rootContent
          .environmentObject(router)
          .environmentObject(themeManager)
          .environmentObject(authController)
          .theme(themeManager.theme)
          .task {
            guard !usesTestShell, environment != nil else { return }
            await restoreSession()
          }
          .onOpenURL { url in
            guard environment != nil else { return }
            Task { await authController.handleCallback(url) }
          }
          .onChange(of: resolvedIdentity, initial: true) { _, identity in
            guard environment != nil else { return }
            mountAccount(identity)
          }
          .onChange(of: backendAuth.resolutionState) { _, state in
            switch state {
            case .denied(.sessionRejected):
              guard let subject = authController.currentUserId else { return }
              let generation = authController.sessionGeneration
              Task { await endRejectedSession(subject: subject, generation: generation) }
            case let .denied(.deletionPending(requestedAt)):
              showDeletionNotice(requestedAt: requestedAt)
              Task { await endDeletionSession() }
            default:
              break
            }
          }
          .onChange(of: scenePhase) { _, phase in
            if phase == .active, accountStack?.session?.isCurrent == true {
              accountStack?.syncController?.start()
            }
          }
      }
    }
  }

  private var resolvedIdentity: AuthenticatedIdentity? {
    guard backendAuth.resolutionState == .ready,
          let identity = backendAuth.identity,
          identity.workosUserId == authController.currentUserId
    else { return nil }
    return identity
  }

  @ViewBuilder
  private var rootContent: some View {
    if let notice = deletionNotice {
      deletionReceiptView(notice)
    } else if let stack = accountStack, authController.isSignedIn, usesTestShell || stack.session?.isCurrent == true {
      MainTabView(
        matchViewModel: stack.matchViewModel,
        historyStore: stack.historyStore,
        matchSyncController: stack.matchSyncController,
        scheduleStore: stack.scheduleStore,
        teamStore: stack.teamStore,
        competitionStore: stack.competitionStore,
        venueStore: stack.venueStore,
        authController: authController,
        connectivityController: stack.syncController,
        requestAccountDeletion: deletionAction(for: stack))
        .environment(\.journalStore, stack.journalStore)
        .environmentObject(stack.diagnostics)
        .id(stack.session?.currentUserId)
    } else if environment == nil && !usesTestShell {
      ContentUnavailableView(
        "RefWatch Setup Required",
        systemImage: "gear.badge.exclamationmark",
        description: Text("This build is missing its RefWatch sign-in configuration."))
    } else if !authController.isAuthStateResolved {
      if let error = authController.lastError {
        retryView(title: "Couldn’t Open Session", message: error.localizedDescription) {
          Task { await restoreSession() }
        }
      } else {
        ProgressView("Opening RefWatch…")
      }
    } else if !authController.isSignedIn {
      SignedOutGateView(requiresSignInAgain: requiresSignInAgain)
    } else if storageUnavailable {
      retryView(title: "Couldn’t Open Match Data", message: "RefWatch couldn’t open this account’s local storage.") {
        mountAccount(resolvedIdentity)
      }
    } else if backendAuth.resolutionState == .denied(.sessionRejected) {
      rejectedSessionView
    } else if case let .denied(reason) = backendAuth.resolutionState {
      retryView(title: "Account Unavailable", message: reason.userMessage) {
        backendAuth.retryIdentityResolution()
      }
    } else if case let .failed(message) = backendAuth.resolutionState {
      retryView(title: "Couldn’t Verify Account", message: message) {
        backendAuth.retryIdentityResolution()
      }
    } else {
      ProgressView("Verifying your account…")
    }
  }

  private func retryView(title: String, message: String, retry: @escaping () -> Void) -> some View {
    ContentUnavailableView {
      Label(title, systemImage: "exclamationmark.circle")
    } description: {
      Text(message)
    } actions: {
      Button("Try Again", action: retry).buttonStyle(.borderedProminent)
      if authController.isSignedIn {
        Button("Sign Out", role: .destructive) {
          Task { try? await authController.signOut() }
        }
        if let error = authController.lastError {
          Text(error.localizedDescription).font(.footnote)
        }
      }
    }
  }

  private var rejectedSessionView: some View {
    ContentUnavailableView {
      Label("Sign In Again", systemImage: "person.crop.circle.badge.exclamationmark")
    } description: {
      Text(BackendAccountDenial.sessionRejected.userMessage)
    } actions: {
      if authController.isPerformingAction {
        ProgressView("Closing your session…")
      } else {
        Button("Sign In Again") {
          guard let subject = authController.currentUserId else { return }
          let generation = authController.sessionGeneration
          Task { await endRejectedSession(subject: subject, generation: generation) }
        }
        .buttonStyle(.borderedProminent)
        if let error = authController.lastError {
          Text(error.localizedDescription).font(.footnote)
        }
      }
    }
  }

  private func endRejectedSession(subject: String, generation: UUID) async {
    guard authController.matchesSession(subject: subject, generation: generation) else { return }
    try? await authController.signOut()
    if !authController.isSignedIn { requiresSignInAgain = true }
  }

  private func deletionAction(for stack: IOSAccountStack) -> (() async throws -> Void)? {
    if let service = stack.deletionService, let session = stack.session {
      return {
        let receipt = try await service.submit()
        try session.assertCurrentSession()
        showDeletionNotice(requestedAt: receipt.requestedAt)
        session.handleAccountDenial(.deletionPending(requestedAt: receipt.requestedAt))
        await endDeletionSession()
      }
    }
    #if DEBUG
    if TestEnvironment.launchesSignedInUITestShell {
      return {
        showDeletionNotice(requestedAt: Date(timeIntervalSince1970: 1_790_000_000))
        await endDeletionSession()
      }
    }
    #endif
    return nil
  }

  private func showDeletionNotice(requestedAt: Date?) {
    if requestedAt != nil || deletionNotice == nil {
      deletionNotice = DeletionNotice(requestedAt: requestedAt)
    }
  }

  private func endDeletionSession() async {
    guard authController.isSignedIn else { return }
    try? await authController.signOut()
  }

  private func deletionReceiptView(_ notice: DeletionNotice) -> some View {
    ContentUnavailableView {
      Label("Account Deletion Requested", systemImage: "checkmark.circle")
    } description: {
      VStack(spacing: 8) {
        if let date = notice.requestedAt {
          Text("Requested \(date.formatted(date: .abbreviated, time: .shortened))")
            .accessibilityIdentifier("deletionRequestDate")
        }
        Text("Deletion is expected within 7 days.")
      }
    } actions: {
      if authController.isSignedIn {
        if let error = authController.lastError {
          Text(error.localizedDescription).font(.footnote)
          Button("Try Sign Out Again") { Task { await endDeletionSession() } }
        } else {
          ProgressView("Signing out…")
        }
      } else {
        Button("Done") { deletionNotice = nil }.buttonStyle(.borderedProminent)
      }
    }
  }

  private func restoreSession() async {
    await authController.restoreSessionIfAvailable()
  }

  private func mountAccount(_ identity: AuthenticatedIdentity?) {
    accountStack?.stop()
    accountStack = nil
    router.selectedTab = .matches
    BackendServiceRegistry.client = nil
    BackendServiceRegistry.referenceCatalog = nil
    storageUnavailable = false
    guard let identity, let environment else { return }
    requiresSignInAgain = false

    do {
      let stack = try IOSAccountStack(
        identity: identity, environment: environment, controller: authController
      ) { [backendAuth] reason in
        backendAuth.denyAccess(to: identity, reason: reason)
      }
      accountStack = stack
      BackendServiceRegistry.client = stack.client
      BackendServiceRegistry.referenceCatalog = stack.referenceCatalog
      if scenePhase == .active { stack.syncController?.start() }
    } catch {
      // Avoid replacing an inaccessible account store with volatile storage.
      AppLog.history.error("Could not open the authenticated account’s persistent store")
      storageUnavailable = true
    }
  }
}

@MainActor
private struct UnavailableIdentityProvider: AuthenticatedIdentityProviding {
  func authenticatedIdentity(
    forWorkOSUserId subject: String,
    forceRefresh: Bool
  ) async throws -> AuthenticatedIdentity {
    throw WorkOSAuthError.authenticationFailed
  }
}
