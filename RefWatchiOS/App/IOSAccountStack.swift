import Combine
import Foundation
import RefWatchCore
import SwiftData
import UIKit

/// A single verified account owns the stores and tokens used by these screens.
@MainActor
final class IOSAccountStack {
  let historyStore: MatchHistoryStoring
  let matchSyncController: MatchHistorySyncControlling?
  let journalStore: JournalEntryStoring
  let scheduleStore: ScheduleStoring
  let teamStore: TeamLibraryStoring
  let competitionStore: CompetitionLibraryStoring
  let venueStore: VenueLibraryStoring
  let matchViewModel: MatchViewModel
  let syncController: ConnectivitySyncController?
  let session: AccountSessionAccess?
  let client: BackendAPIClient?
  let deletionService: BackendAccountDeletionService?
  let diagnostics: SyncDiagnosticsCenter
  private var fixtureObservation: AnyCancellable?
  let referenceCatalog: (any ReferenceCatalogServing)?

  private static let schema = Schema([
    CompletedMatchRecord.self,
    JournalEntryRecord.self,
    TeamRecord.self,
    PlayerRecord.self,
    TeamOfficialRecord.self,
    ScheduledMatchRecord.self,
    CompetitionRecord.self,
    VenueRecord.self,
  ])

  init(
    identity: AuthenticatedIdentity,
    environment: BackendEnvironment,
    controller: WorkOSAuthController,
    onAccountDenial: @escaping (BackendAccountDenial) -> Void) throws
  {
    guard let userId = UUID(uuidString: identity.appUserId) else {
      throw WorkOSAuthError.authenticationFailed
    }
    let transport = URLSessionBackendHTTPTransport()
    let auth = AccountSessionAccess(
      identity: identity,
      controller: controller,
      onRevoke: { transport.cancel() },
      onAccountDenial: onAccountDenial)
    try auth.assertCurrentSession()
    let scope = environment.accountScope(for: userId)
    let (container, directory) = try Self.makeAccountStore(scope: scope)
    let notifications = NotificationCenter()
    diagnostics = SyncDiagnosticsCenter(center: notifications)

    let backend = BackendAPIClient(
      baseURL: environment.baseURL,
      tokenProvider: auth,
      transport: transport)
    let history = BackendMatchHistoryRepository(
      store: SwiftDataMatchHistoryStore(container: container, auth: auth),
      authStateProvider: auth,
      api: BackendMatchRepositoryAPI(client: backend),
      backlog: BackendMatchSyncBacklogStore(scope: scope),
      deviceIdProvider: { UIDevice.current.identifierForVendor?.uuidString },
      diagnosticsNotifications: notifications)
    let schedule = BackendScheduleRepository(
      store: SwiftDataScheduleStore(container: container, auth: auth),
      authStateProvider: auth,
      api: BackendScheduleRepositoryAPI(client: backend),
      backlog: BackendScheduleSyncBacklogStore(scope: scope),
      diagnosticsNotifications: notifications)
    let teams = BackendTeamLibraryRepository(
      store: SwiftDataTeamLibraryStore(container: container, auth: auth),
      authStateProvider: auth,
      api: BackendTeamRepositoryAPI(client: backend),
      backlog: BackendTeamSyncBacklogStore(scope: scope),
      diagnosticsNotifications: notifications)
    let competitions = BackendCompetitionLibraryRepository(
      store: SwiftDataCompetitionLibraryStore(container: container, auth: auth),
      authStateProvider: auth,
      api: BackendCompetitionRepositoryAPI(client: backend),
      backlog: BackendCompetitionSyncBacklogStore(scope: scope),
      diagnosticsNotifications: notifications)
    let venues = BackendVenueLibraryRepository(
      store: SwiftDataVenueLibraryStore(container: container, auth: auth),
      authStateProvider: auth,
      api: BackendVenueRepositoryAPI(client: backend),
      backlog: BackendVenueSyncBacklogStore(scope: scope),
      diagnosticsNotifications: notifications)

    historyStore = history
    matchSyncController = history
    journalStore = BackendJournalRepository(
      authStateProvider: auth, api: BackendJournalRepositoryAPI(client: backend))
    scheduleStore = schedule
    teamStore = teams
    competitionStore = competitions
    venueStore = venues
    matchViewModel = MatchViewModel(
      history: history,
      haptics: IOSHaptics(),
      lifecycleHaptics: IOSMatchLifecycleHaptics(),
      activeMatchSessionStore: FileActiveMatchSessionStore(directory: directory),
      scheduleStatusUpdater: MatchScheduleStatusUpdater(scheduleStore: schedule))
    syncController = ConnectivitySyncController(
      history: history, auth: auth, teamStore: teams, competitionStore: competitions, venueStore: venues,
      scheduleStore: schedule, diagnosticsNotifications: notifications)
    session = auth
    client = backend
    deletionService = BackendAccountDeletionService(client: backend, identity: identity)
    referenceCatalog = BackendReferenceCatalogService(client: backend)
    let fixtureChanges = schedule.changesPublisher.map { _ in () }
    let resultChanges = NotificationCenter.default.publisher(for: .matchHistoryDidChange).map { _ in () }
    fixtureObservation = fixtureChanges.merge(with: resultChanges)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.reconcileCompletedFixtures() }
  }

  init(testAuth: WorkOSAuthController) throws {
    let container = try DefaultModelContainerBuilder().makeInMemory(schema: Self.schema)
    let history = SwiftDataMatchHistoryStore(container: container, auth: testAuth)
    let teams = InMemoryTeamLibraryStore()
    historyStore = history
    matchSyncController = nil
    journalStore = InMemoryJournalStore()
    scheduleStore = InMemoryScheduleStore()
    teamStore = teams
    competitionStore = InMemoryCompetitionLibraryStore()
    venueStore = InMemoryVenueLibraryStore()
    matchViewModel = MatchViewModel(history: history, haptics: NoopHaptics(), lifecycleHaptics: NoopMatchLifecycleHaptics())
    syncController = nil
    session = nil
    client = nil
    deletionService = nil
    diagnostics = SyncDiagnosticsCenter(center: NotificationCenter())
    #if DEBUG
    referenceCatalog = UITestReferenceCatalogService()
    if TestEnvironment.launchesSignedInUITestShell {
      _ = try teams.createTeam(name: "Metro Library FC", shortName: "MLF", division: "UI Test")
      _ = try teams.createTeam(name: "Rivals Library FC", shortName: "RLF", division: "UI Test")
    }
    #else
    referenceCatalog = nil
    #endif
  }

  func stop() {
    fixtureObservation?.cancel()
    session?.revoke()
    syncController?.stop()
  }

  private func reconcileCompletedFixtures() {
    guard session?.isCurrent == true else { return }
    let fixtures = scheduleStore.loadAll().filter { $0.status == .scheduled || $0.status == .inProgress }
    guard !fixtures.isEmpty else { return }
    let completed = (try? historyStore.loadAll()) ?? []
    let completedFixtureIds = Set(completed.compactMap(\.scheduledMatchId))
    for var fixture in fixtures where completedFixtureIds.contains(fixture.id) {
      fixture.status = .completed
      try? scheduleStore.save(fixture)
    }
  }

  static func makeAccountStore(scope: String, rootDirectory: URL? = nil) throws -> (ModelContainer, URL) {
    let root = try rootDirectory ?? FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let directory = root
      .appendingPathComponent("RefWatchAccounts", isDirectory: true)
      .appendingPathComponent(scope, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configuration = ModelConfiguration(
      schema: schema,
      url: directory.appendingPathComponent("RefWatch.store"),
      cloudKitDatabase: .none)
    return (try ModelContainer(for: schema, configurations: [configuration]), directory)
  }
}

#if DEBUG
private final class UITestReferenceCatalogService: ReferenceCatalogServing {
  func fetchReferenceTeams(seasonYear: Int) async throws -> [ReferenceTeamOption] {
    guard seasonYear == ReferenceCatalogService.seasonYear else { return [] }
    return ReferenceCatalogService.previewReferenceTeams
  }

  func fetchReferenceCompetitions(seasonYear: Int) async throws -> [ReferenceCompetitionOption] {
    ReferenceCatalogService.fixtureCompetitionRows(seasonYear: seasonYear).map {
      ReferenceCompetitionOption(id: $0.id, code: $0.code, name: $0.name)
    }
  }
}
#endif
