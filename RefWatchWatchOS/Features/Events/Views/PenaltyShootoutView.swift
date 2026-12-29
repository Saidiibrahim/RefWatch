//
//  PenaltyShootoutView.swift
//  RefWatchWatchOS
//
//  Description: Penalty shootout flow with attempts and tallies for each team.
//

import RefWatchCore
import SwiftUI
import WatchKit

struct PenaltyShootoutView: View {
  let matchViewModel: MatchViewModel
  let lifecycle: MatchLifecycleCoordinator
  @Environment(\.theme) private var theme
  @Environment(\.watchLayoutScale) private var layout
  @State private var showingPanelActions = false
  @State private var lastKickAt: ContinuousClock.Instant?

  var body: some View {
    let teamToKick = self.matchViewModel.nextPenaltyTeam
    let isDecided = self.matchViewModel.isPenaltyShootoutDecided
    let visibleRounds = self.visibleRounds(teamToKick: teamToKick, isDecided: isDecided)
    let spacing = self.layout.dimension(self.theme.spacing.s, minimum: 5)

    VStack(spacing: spacing) {
      self.statusBanner(teamToKick: teamToKick)

      HStack(spacing: spacing) {
        self.teamPanel(for: .home, isActive: teamToKick == .home && !isDecided, visibleRounds: visibleRounds)
        self.teamPanel(for: .away, isActive: teamToKick == .away && !isDecided, visibleRounds: visibleRounds)
      }

      self.shootoutActions(teamToKick: teamToKick, isDecided: isDecided)
    }
    .padding(.horizontal, self.layout.dimension(self.theme.spacing.s, minimum: 7))
    .padding(.top, self.theme.spacing.xs)
    .padding(.bottom, self.layout.safeAreaBottomPadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(self.theme.colors.backgroundPrimary.ignoresSafeArea())
    .confirmationDialog("Penalty Options", isPresented: self.$showingPanelActions, titleVisibility: .visible) {
      if self.matchViewModel.homePenaltiesTaken + self.matchViewModel.awayPenaltiesTaken > 0 {
        Button("Undo Last Kick", action: self.handleUndo)
      }

      if !isDecided {
        Button("Swap Kicking Order") { self.matchViewModel.swapPenaltyOrder() }
      }

      Button("Cancel", role: .cancel) {}
    }
  }

  private func teamPanel(for team: TeamSide, isActive: Bool, visibleRounds: Range<Int>) -> some View {
    let isHome = team == .home
    return PenaltyTeamPanel(
      side: team,
      title: self.teamName(team),
      scored: isHome ? self.matchViewModel.homePenaltiesScored : self.matchViewModel.awayPenaltiesScored,
      results: isHome ? self.matchViewModel.homePenaltyResults : self.matchViewModel.awayPenaltyResults,
      rounds: visibleRounds,
      isActive: isActive,
      onLongPress: self.presentPanelActions)
  }

  private func visibleRounds(teamToKick: TeamSide, isDecided: Bool) -> Range<Int> {
    // Both teams show the same rounds. Follow the next kick when one is still due.
    let homeTaken = self.matchViewModel.homePenaltiesTaken
    let awayTaken = self.matchViewModel.awayPenaltiesTaken
    let nextRound = teamToKick == .home ? homeTaken : awayTaken
    let focus = isDecided ? max(homeTaken, awayTaken) - 1 : nextRound
    let start = max(0, focus - 4)
    let end = max(self.matchViewModel.penaltyRoundsVisible, focus + 1)
    return start..<min(start + 5, end)
  }

  @ViewBuilder
  private func statusBanner(teamToKick: TeamSide) -> some View {
    if self.matchViewModel.isPenaltyShootoutDecided, let winner = self.matchViewModel.penaltyWinner {
      Text("Winner · \(self.teamName(winner))")
        .font(self.theme.typography.cardMeta.weight(.bold))
        .lineLimit(1)
        .allowsTightening(true)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, self.theme.spacing.s)
        .padding(.vertical, self.theme.spacing.xs)
        .foregroundStyle(self.theme.colors.textInverted)
        .frame(maxWidth: .infinity, minHeight: 27)
        .background(
          self.theme.colors.matchPositive,
          in: RoundedRectangle(cornerRadius: self.theme.components.chipCornerRadius))
        .accessibilityIdentifier("penaltyWinner")
    } else {
      VStack(spacing: 0) {
        if self.matchViewModel.isSuddenDeathActive {
          Text("Sudden Death")
            .font(self.theme.typography.cardMeta)
            .foregroundStyle(self.theme.colors.matchNeutral)
        }

        Text("To kick · \(self.teamName(teamToKick))")
          .font(self.theme.typography.cardMeta.weight(.semibold))
          .accessibilityLabel(Text("\(self.teamName(teamToKick)) to kick"))
          .foregroundStyle(self.theme.colors.textPrimary)
          .lineLimit(1)
          .allowsTightening(true)
          .minimumScaleFactor(0.74)
          .multilineTextAlignment(.center)
          .accessibilityIdentifier("penaltyTeamToKick")
      }
    }
  }

  private func shootoutActions(teamToKick: TeamSide, isDecided: Bool) -> some View {
    let turn = self.matchViewModel.penaltyTurnID
    return HStack(spacing: self.layout.dimension(self.theme.spacing.xs, minimum: 4)) {
      if isDecided {
        Button {
          self.handleEndShootout(turn: turn)
        } label: {
          self.actionTitle(
            "End Shootout",
            foreground: self.theme.colors.textPrimary,
            background: self.theme.colors.accentPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("endShootoutButton")
      } else {
        let teamName = self.teamName(teamToKick)
        Button {
          self.recordKick(for: teamToKick, result: .scored, turn: turn)
        } label: {
          self.actionTitle(
            "Score",
            foreground: self.theme.colors.textInverted,
            background: self.theme.colors.matchPositive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Score penalty for \(teamName)"))
        .accessibilityIdentifier(teamToKick == .home ? "homeScorePenaltyBtn" : "awayScorePenaltyBtn")

        Button {
          self.recordKick(for: teamToKick, result: .missed, turn: turn)
        } label: {
          self.actionTitle(
            "Miss",
            foreground: self.theme.colors.textPrimary,
            background: self.theme.colors.backgroundElevated)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Miss penalty for \(teamName)"))
        .accessibilityIdentifier(teamToKick == .home ? "homeMissPenaltyBtn" : "awayMissPenaltyBtn")
      }

      Button(action: self.presentPanelActions) {
        Image(systemName: "ellipsis.circle")
          .font(.system(size: 24))
          .foregroundStyle(self.theme.colors.textPrimary)
          .frame(width: 44, height: 44)
          .background(self.theme.colors.backgroundElevated, in: self.actionShape)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Penalty Options")
      .accessibilityIdentifier("penaltyOptionsButton")
    }
  }

  private var actionShape: RoundedRectangle {
    RoundedRectangle(cornerRadius: self.theme.components.cardCornerRadius, style: .continuous)
  }

  private func actionTitle(_ title: LocalizedStringKey, foreground: Color, background: Color) -> some View {
    Text(title)
      .font(self.theme.typography.cardHeadline)
      .lineLimit(1)
      .minimumScaleFactor(0.72)
      .foregroundStyle(foreground)
      .padding(.horizontal, self.theme.spacing.xs)
      .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
      .background(background, in: self.actionShape)
  }

  private func teamName(_ team: TeamSide) -> String {
    team == .home ? self.matchViewModel.homeTeamDisplayName : self.matchViewModel.awayTeamDisplayName
  }

  private func isRepeatTap(at now: ContinuousClock.Instant) -> Bool {
    guard let lastKickAt else { return false }
    return lastKickAt.duration(to: now) < .milliseconds(325)
  }

  private func recordKick(for team: TeamSide, result: PenaltyAttemptDetails.Result, turn: UUID) {
    let now = ContinuousClock.now
    guard !self.isRepeatTap(at: now),
          self.matchViewModel.recordPenaltyAttempt(team: team, result: result, forTurn: turn) else { return }
    self.lastKickAt = now
  }

  private func presentPanelActions() {
    WKInterfaceDevice.current().play(.click)
    self.showingPanelActions = true
  }

  private func handleEndShootout(turn: UUID) {
    guard !self.isRepeatTap(at: ContinuousClock.now),
          self.matchViewModel.finishDecidedShootout(forTurn: turn) else { return }
    WKInterfaceDevice.current().play(.success)
    self.lifecycle.goToFinished()
  }

  private func handleUndo() {
    if !self.matchViewModel.undoLastPenaltyAttempt() {
      WKInterfaceDevice.current().play(.failure)
    }
  }
}

private struct PenaltyTeamPanel: View {
  @Environment(\.theme) private var theme

  let side: TeamSide
  let title: String
  let scored: Int
  let results: [PenaltyAttemptDetails.Result]
  let rounds: Range<Int>
  let isActive: Bool
  let onLongPress: () -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: self.theme.components.cardCornerRadius, style: .continuous)
    VStack(spacing: self.theme.spacing.xs) {
      Text(self.title)
        .font(self.theme.typography.cardMeta.weight(.semibold))
        .foregroundStyle(self.theme.colors.textPrimary)
        .lineLimit(2, reservesSpace: true)
        .multilineTextAlignment(.center)
        .allowsTightening(true)
        .minimumScaleFactor(0.7)

      Text("\(self.scored) / \(self.results.count)")
        .font(self.theme.typography.cardMeta)
        .monospacedDigit()
        .foregroundStyle(self.theme.colors.textPrimary)
        .accessibilityLabel(Text("\(self.scored) scored, \(self.results.count) taken"))
        .accessibilityIdentifier(self.side == .home ? "homePenaltyTally" : "awayPenaltyTally")

      HStack(spacing: self.theme.spacing.xs) {
        ForEach(self.rounds, id: \.self) { index in
          self.roundDot(index).frame(width: 8, height: 8)
        }
      }
      .accessibilityHidden(true)
    }
    .padding(.horizontal, self.theme.spacing.xs)
    .padding(.vertical, self.theme.spacing.s)
    .frame(maxWidth: .infinity)
    .background(self.theme.colors.backgroundElevated, in: shape)
    .overlay {
      shape.strokeBorder(self.isActive ? self.theme.colors.matchPositive : .clear, lineWidth: 2)
    }
    .contentShape(shape)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(self.side == .home ? "homePenaltyPanel" : "awayPenaltyPanel")
    .onLongPressGesture(minimumDuration: 0.7, perform: self.onLongPress)
  }

  @ViewBuilder
  private func roundDot(_ index: Int) -> some View {
    if index >= self.results.count {
      Circle().strokeBorder(
        self.isActive && index == self.results.count ? self.theme.colors.matchPositive : self.theme.colors
          .textSecondary,
        lineWidth: 1)
    } else if self.results[index] == .scored {
      Circle().fill(self.theme.colors.matchPositive)
    } else {
      Image(systemName: "xmark")
        .font(.system(size: 8, weight: .bold))
        .foregroundStyle(self.theme.colors.matchCritical)
    }
  }
}

#Preview("Penalties – 41mm") {
  PenaltyShootoutView(matchViewModel: MatchViewModel(haptics: WatchHaptics()), lifecycle: MatchLifecycleCoordinator())
    .watchLayoutScale(WatchLayoutScale(category: .compact))
}

#Preview("Penalties – Ultra") {
  PenaltyShootoutView(matchViewModel: MatchViewModel(haptics: WatchHaptics()), lifecycle: MatchLifecycleCoordinator())
    .watchLayoutScale(WatchLayoutScale(category: .expanded))
}
