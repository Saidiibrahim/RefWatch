//
//  MatchActionsSheet.swift
//  RefWatchiOS
//
//  iOS actions hub for recording detailed match events.
//

import RefWatchCore
import SwiftUI

struct MatchActionsSheet: View {
  let matchViewModel: MatchViewModel
  var onRecordGoal: (() -> Void)?
  var onRecordCard: (() -> Void)?
  var onRecordSubstitution: (() -> Void)?
  var pendingKickoffTitle: String?
  var onOpenPendingKickoff: (() -> Void)?
  var onEndPeriod: (() -> Void)?
  var onFinishMatch: (() -> Void)?

  @State private var showGoalFlow = false
  @State private var showCardFlow = false
  @State private var showSubFlow = false
  @State private var showEndPeriodConfirm = false
  @State private var showFullTime = false
  @State private var showResetConfirm = false
  @State private var showResetFailure = false
  @State private var showAbandonConfirm = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section("Events") {
          Button {
            if let onRecordGoal {
              onRecordGoal()
            } else {
              self.showGoalFlow = true
            }
          } label: {
            Label("Record Goal", systemImage: "soccerball")
          }

          Button {
            if let onRecordCard {
              onRecordCard()
            } else {
              self.showCardFlow = true
            }
          } label: {
            Label("Record Card", systemImage: "rectangle.fill")
          }

          Button {
            if let onRecordSubstitution {
              onRecordSubstitution()
            } else {
              self.showSubFlow = true
            }
          } label: {
            Label("Record Substitution", systemImage: "arrow.up.arrow.down")
          }
        }

        Section("Period") {
          if self.matchViewModel.isMatchInProgress,
             self.matchViewModel.pendingPeriodBoundaryDecision == nil {
            if self.matchViewModel.isPaused {
              Button {
                self.matchViewModel.resumeMatch()
                self.dismiss()
              } label: { Label("Resume Timer", systemImage: "play.circle") }
            } else {
              Button {
                self.matchViewModel.pauseMatch()
                self.dismiss()
              } label: { Label("Pause Timer", systemImage: "pause.circle") }
            }
          }
          periodButtons
        }

        Section("Finish") {
          Button(role: .destructive) {
            if let onFinishMatch {
              onFinishMatch()
            } else {
              self.showFullTime = true
            }
          } label: { Label("Finish Match", systemImage: "flag.checkered") }
        }

        Section("Options") {
          Button {
            self.showResetConfirm = true
          } label: { Label("Reset Match", systemImage: "arrow.counterclockwise") }

          Button(role: .destructive) {
            self.showAbandonConfirm = true
          } label: { Label("Abandon Match", systemImage: "xmark.circle") }
        }
      }
      .navigationTitle("Match Actions")
      .navigationBarTitleDisplayMode(.inline)
      .sheet(isPresented: self.$showGoalFlow) {
        GoalEventFlowView(matchViewModel: self.matchViewModel)
      }
      .sheet(isPresented: self.$showCardFlow) {
        CardEventFlowView(matchViewModel: self.matchViewModel)
      }
      .sheet(isPresented: self.$showSubFlow) {
        SubstitutionEventFlowView(matchViewModel: self.matchViewModel)
      }
      .sheet(isPresented: self.$showFullTime) {
        FullTimeView_iOS(matchViewModel: self.matchViewModel)
      }
      .confirmationDialog(
        "",
        isPresented: self.$showEndPeriodConfirm,
        titleVisibility: .hidden,
        actions: self.endPeriodConfirmationActions,
        message: self.endPeriodConfirmationMessage)
      .alert(
        "Reset Match",
        isPresented: self.$showResetConfirm,
        actions: self.resetAlertActions,
        message: self.resetAlertMessage)
      .alert("Couldn’t Reset Match", isPresented: self.$showResetFailure) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("Your match is still open. Its score and events are unchanged.")
      }
      .alert(
        "Abandon Match",
        isPresented: self.$showAbandonConfirm,
        actions: self.abandonAlertActions,
        message: self.abandonAlertMessage)
    }
  }
}

extension MatchActionsSheet {
  @ViewBuilder
  private func endPeriodConfirmationActions() -> some View {
    Button("Yes") {
      guard self.canEndPeriod else { return }
      if let onEndPeriod {
        onEndPeriod()
      } else {
        self.matchViewModel.endCurrentPeriod()
      }
    }
    Button("No", role: .cancel) {}
  }

  private func endPeriodConfirmationMessage() -> some View {
    Text(self.endPeriodConfirmationText)
  }

  @ViewBuilder
  private func resetAlertActions() -> some View {
    Button("Cancel", role: .cancel) {}
    Button("Reset", role: .destructive) {
      guard self.matchViewModel.resetMatch() else {
        self.showResetFailure = true
        return
      }
      self.dismiss()
    }
  }

  private func resetAlertMessage() -> some View {
    Text("This will reset score, cards, and events. This cannot be undone.")
  }

  @ViewBuilder
  private func abandonAlertActions() -> some View {
    Button("Cancel", role: .cancel) {}
    Button("Abandon", role: .destructive) {
      self.matchViewModel.abandonMatch()
      self.dismiss()
    }
  }

  private func abandonAlertMessage() -> some View {
    Text("This will end the match immediately and record it as abandoned.")
  }

  private var endPeriodConfirmationText: String {
    if self.matchViewModel.currentPeriodEndsMatch {
      return "Are you sure you want to 'End Match'?"
    }
    return "Are you sure you want to 'End Half'?"
  }

  private var canEndPeriod: Bool {
    !self.matchViewModel.isFinalSavePending
      && (self.matchViewModel.isMatchInProgress || self.matchViewModel.pendingPeriodBoundaryDecision != nil)
  }

  @ViewBuilder
  private var periodButtons: some View {
    if self.canEndPeriod {
      Button(role: .destructive) {
        self.showEndPeriodConfirm = true
      } label: { Label("End Current Period", systemImage: "stop.circle") }
    } else if let pendingKickoffTitle, let onOpenPendingKickoff {
      Button(action: onOpenPendingKickoff) {
        Label(pendingKickoffTitle, systemImage: "forward.fill")
      }
    }
  }
}
