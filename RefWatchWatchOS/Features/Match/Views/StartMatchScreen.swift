//
//  StartMatchScreen.swift
//  RefereeAssistant
//
//  Description: Hosts the start-flow hub surface and emits navigation callbacks
//  so the parent coordinator can push saved matches or match settings screens.
//

import SwiftUI
import RefWatchCore

struct StartMatchScreen: View {
    @Environment(\.theme) private var theme
    let matchViewModel: MatchViewModel
    let lifecycle: MatchLifecycleCoordinator
    @State private var showStartFailure = false
    @Environment(\.dismiss) private var dismiss
    let onNavigate: (MatchRoute) -> Void

    var body: some View {
        StartMatchOptionsView(
            onSelectMatch: { open(.savedMatches) },
            onCreateMatch: { open(.createMatch) }
        )
        .background(theme.colors.backgroundPrimary.ignoresSafeArea())
        .navigationTitle("Start Match")
        .alert("Couldn’t Start Match", isPresented: $showStartFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The previous match couldn’t be cleared. Try again.")
        }
        .onChange(of: lifecycle.state) { _, newValue in
            // When lifecycle moves past idle, close the entire start flow and reset navigation.
            if newValue != .idle {
                dismiss()
            }
        }
    }
}

private extension StartMatchScreen {
    func open(_ route: MatchRoute) {
        guard !matchViewModel.hasMatchToResume, matchViewModel.resetMatch() else {
            showStartFailure = true
            return
        }
        onNavigate(route)
    }
}

struct StartMatchScreen_Previews: PreviewProvider {
    static var previews: some View {
        StartMatchScreen(
            matchViewModel: MatchViewModel(haptics: WatchHaptics()),
            lifecycle: MatchLifecycleCoordinator(),
            onNavigate: { _ in }
        )
    }
}
