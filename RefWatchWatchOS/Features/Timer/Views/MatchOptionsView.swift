//
//  MatchOptionsView.swift
//  RefWatchWatchOS
//
//  Description: Options menu for match management actions during gameplay
//

import RefWatchCore
import SwiftUI

/// Options menu providing various match management actions
struct MatchOptionsView: View {
  let matchViewModel: MatchViewModel
  var lifecycle: MatchLifecycleCoordinator?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme

  // State for controlling alert presentations
  @State private var showingDiscardConfirmation = false
  @State private var showingDiscardFailure = false
  @State private var showingAbandonConfirmation = false

  var body: some View {
    NavigationStack {
      List {
        Section("Options") {
          ActionButton(
            title: "Abandon match",
            icon: "xmark.circle",
            color: self.theme.colors.accentMuted)
          {
            self.showingAbandonConfirmation = true
          }

          ActionButton(
            title: "Discard match",
            icon: "trash",
            color: self.theme.colors.matchCritical)
          {
            self.showingDiscardConfirmation = true
          }
          .accessibilityIdentifier("discardMatchOption")
        }
      }
      .listStyle(.carousel)
      .scrollContentBackground(.hidden)
      .background(self.theme.colors.backgroundPrimary)
    }
    .tint(self.theme.colors.accentSecondary)
    .alert("Discard Match?", isPresented: self.$showingDiscardConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Discard", role: .destructive) {
        guard self.matchViewModel.navigateHome() else {
          self.showingDiscardFailure = true
          return
        }
        self.lifecycle?.resetToStart()
        self.dismiss()
      }
    } message: {
      Text("Return to Start without saving the score or events. This cannot be undone.")
    }
    .alert("Couldn’t Discard Match", isPresented: self.$showingDiscardFailure) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("Your match is still open. Try again when you’re ready.")
    }
    .alert("Abandon Match", isPresented: self.$showingAbandonConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Abandon", role: .destructive) {
        self.matchViewModel.abandonMatch()
        self.dismiss()
      }
    } message: {
      Text("End play now and review the result at Full Time.")
    }
  }
}

#Preview {
  MatchOptionsView(matchViewModel: MatchViewModel(haptics: WatchHaptics()))
}
