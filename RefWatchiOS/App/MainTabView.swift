//
//  MainTabView.swift
//  RefWatchiOS
//
//  Minimal TabView scaffold for iOS with placeholder tabs
//

import SwiftUI
import RefWatchCore

struct MainTabView: View {
    @EnvironmentObject private var router: AppRouter
    @Environment(\.theme) private var theme
    let matchViewModel: MatchViewModel
    let historyStore: MatchHistoryStoring
    let matchSyncController: MatchHistorySyncControlling?
    let scheduleStore: ScheduleStoring
    let teamStore: TeamLibraryStoring
    let competitionStore: CompetitionLibraryStoring
    let venueStore: VenueLibraryStoring
    let authController: WorkOSAuthController
    let connectivityController: ConnectivitySyncController?
    var requestAccountDeletion: (() async throws -> Void)? = nil

    var body: some View {
        TabView(selection: $router.selectedTab) {
            MatchesTabView(
                matchViewModel: matchViewModel,
                historyStore: historyStore,
                matchSyncController: matchSyncController,
                scheduleStore: scheduleStore,
                teamStore: teamStore,
                competitionStore: competitionStore,
                venueStore: venueStore
            )
                .tabItem { Label("Matches", systemImage: "sportscourt") }
                .tag(AppRouter.Tab.matches)

            TrendsTabView()
                .tabItem { Label("Trends", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppRouter.Tab.trends)

            AssistantTabView()
                .tabItem { Label("Assistant", systemImage: "brain.head.profile") }
                .tag(AppRouter.Tab.assistant)

            SettingsTabView(
                historyStore: historyStore,
                matchSyncController: matchSyncController,
                scheduleStore: scheduleStore,
                teamStore: teamStore,
                competitionStore: competitionStore,
                venueStore: venueStore,
                connectivityController: connectivityController,
                authController: authController,
                requestAccountDeletion: requestAccountDeletion
            )
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(AppRouter.Tab.settings)
        }
        .tint(theme.colors.accentSecondary)
    }
}

#if DEBUG
#Preview {
    let authController = WorkOSAuthController.previewSignedIn()
    MainTabView(
        matchViewModel: MatchViewModel(haptics: NoopHaptics()),
        historyStore: MatchHistoryService(),
        matchSyncController: nil,
        scheduleStore: InMemoryScheduleStore(),
        teamStore: InMemoryTeamLibraryStore(),
        competitionStore: InMemoryCompetitionLibraryStore(),
        venueStore: InMemoryVenueLibraryStore(),
        authController: authController,
        connectivityController: nil
    )
        .environmentObject(AppRouter.preview())
}
#endif
