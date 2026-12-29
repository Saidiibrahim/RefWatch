//
//  StartMatchScreen.swift
//  RefereeAssistant
//
//  Description: Hosts the start-flow hub surface and emits navigation callbacks
//  so the parent coordinator can push saved matches or match settings screens.
//

import RefWatchCore
import SwiftUI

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
      onCreateMatch: { open(.createMatch) })
      .background(self.theme.colors.backgroundPrimary.ignoresSafeArea())
      .navigationTitle("Start Match")
      .alert("Couldn’t Start Match", isPresented: self.$showStartFailure) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("The previous match couldn’t be cleared. Try again.")
      }
      .onChange(of: self.lifecycle.state) { _, newValue in
        // When lifecycle moves past idle, close the entire start flow and reset navigation.
        if newValue != .idle {
          self.dismiss()
        }
      }
  }
}

extension StartMatchScreen {
  private func open(_ route: MatchRoute) {
    guard !self.matchViewModel.hasMatchToResume, self.matchViewModel.resetMatch() else {
      self.showStartFailure = true
      return
    }
    self.onNavigate(route)
  }
}

struct StartMatchScreen_Previews: PreviewProvider {
  static var previews: some View {
    StartMatchScreen(
      matchViewModel: MatchViewModel(haptics: WatchHaptics()),
      lifecycle: MatchLifecycleCoordinator(),
      onNavigate: { _ in })
  }
}
