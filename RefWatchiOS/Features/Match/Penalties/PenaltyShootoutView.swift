import RefWatchCore
import SwiftUI

struct PenaltyShootoutView: View {
  let matchViewModel: MatchViewModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.colorScheme) private var colorScheme
  @State private var lastKickAt: ContinuousClock.Instant?

  var body: some View {
    let side = matchViewModel.nextPenaltyTeam
    let turn = matchViewModel.penaltyTurnID
    let decided = matchViewModel.isPenaltyShootoutDecided
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: theme.spacing.l) {
          VStack(alignment: .leading, spacing: theme.spacing.s) {
            if decided, let winner = matchViewModel.penaltyWinner {
              Label("Shootout complete", systemImage: "flag.checkered")
                .font(.headline)
                .foregroundStyle(.secondary)
              Text(String(format: NSLocalizedString("shootout_winner_format", comment: ""), teamName(winner)))
                .font(.largeTitle.bold())
                .accessibilityIdentifier("penaltyWinner")
            } else {
              if matchViewModel.isSuddenDeathActive {
                Text("shootout_sudden_death").font(.headline).foregroundStyle(.secondary)
              } else {
                Text("Round \(round(for: side)) of \(matchViewModel.penaltyRoundsVisible)")
                  .font(.headline)
                  .foregroundStyle(.secondary)
              }
              Text("\(teamName(side)) to kick")
                .font(.largeTitle.bold())
                .accessibilityIdentifier("penaltyTeamToKick")
            }
          }
          .accessibilityAddTraits(.isHeader)
          teamCard(.home, highlighted: decided ? matchViewModel.penaltyWinner == .home : side == .home)
          teamCard(.away, highlighted: decided ? matchViewModel.penaltyWinner == .away : side == .away)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .safeAreaInset(edge: .bottom) {
        actions(for: side, turn: turn, decided: decided)
      }
      .navigationTitle("shootout_nav_title")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") { dismiss() }
        }
        if !decided {
          ToolbarItem(placement: .topBarTrailing) {
            Menu("Penalty Options", systemImage: "ellipsis.circle") {
              Button("Swap Kicking Order", systemImage: "arrow.up.arrow.down") {
                matchViewModel.swapPenaltyOrder()
              }
            }
          }
        }
      }
    }
    .tint(accent)
  }

  private var accent: Color {
    colorScheme == .light ? theme.colors.accentPrimary : theme.colors.accentSecondary
  }

  private func teamName(_ side: TeamSide) -> String {
    side == .home ? matchViewModel.homeTeamDisplayName : matchViewModel.awayTeamDisplayName
  }

  private func round(for side: TeamSide) -> Int {
    1 + (side == .home ? matchViewModel.homePenaltiesTaken : matchViewModel.awayPenaltiesTaken)
  }

  private func teamCard(_ side: TeamSide, highlighted: Bool) -> some View {
    let results = side == .home ? matchViewModel.homePenaltyResults : matchViewModel.awayPenaltyResults
    let goals = side == .home ? matchViewModel.homePenaltiesScored : matchViewModel.awayPenaltiesScored
    let count = max(matchViewModel.penaltyRoundsVisible,
                    matchViewModel.isPenaltyShootoutDecided ? 0 : round(for: matchViewModel.nextPenaltyTeam))
    let shape = RoundedRectangle(cornerRadius: theme.components.cardCornerRadius, style: .continuous)
    return VStack(alignment: .leading, spacing: theme.spacing.m) {
      HStack(alignment: .firstTextBaseline) {
        Text(teamName(side)).font(.title3.bold())
        Spacer()
        Text("\(goals) / \(results.count)")
          .font(.title3.monospacedDigit().bold())
          .fixedSize()
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 24), spacing: theme.spacing.s)], alignment: .leading) {
        ForEach(0..<count, id: \.self) { index in
          if index < results.count {
            let scored = results[index] == .scored
            Image(systemName: scored ? "checkmark.circle.fill" : "xmark.circle.fill")
              .foregroundStyle(scored ? Color.green : Color.red)
          } else {
            Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
          }
        }
      }
      .font(.title3)
      .accessibilityHidden(true)
    }
    .padding()
    .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
    .overlay(shape.stroke(highlighted ? accent : .clear, lineWidth: 2))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text("\(teamName(side)), \(goals) scored from \(results.count) kicks"))
  }

  private func actions(for side: TeamSide, turn: UUID, decided: Bool) -> some View {
    VStack(spacing: theme.spacing.s) {
      if decided {
        Button {
          guard !isRepeatTap else { return }
          matchViewModel.finishDecidedShootout(forTurn: turn)
        } label: {
          Label("shootout_end_cta", systemImage: "flag.checkered").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(theme.colors.accentPrimary)
        .accessibilityIdentifier("endShootoutButton")
      } else {
        let layout = typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(spacing: theme.spacing.s))
          : AnyLayout(HStackLayout(spacing: theme.spacing.m))
        layout {
          Button { record(.scored, side: side, turn: turn) } label: {
            Label("shootout_score", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .tint(theme.colors.accentPrimary)
          .accessibilityLabel(Text("Score penalty for \(teamName(side))"))
          .accessibilityIdentifier(side == .home ? "homeScorePenaltyBtn" : "awayScorePenaltyBtn")

          Button { record(.missed, side: side, turn: turn) } label: {
            Label("shootout_miss", systemImage: "xmark.circle.fill").frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
          .accessibilityLabel(Text("Miss penalty for \(teamName(side))"))
          .accessibilityIdentifier(side == .home ? "homeMissPenaltyBtn" : "awayMissPenaltyBtn")
        }
      }
      Button("Undo Last Kick", systemImage: "arrow.uturn.backward") {
        _ = matchViewModel.undoLastPenaltyAttempt()
      }
      .disabled(matchViewModel.homePenaltiesTaken + matchViewModel.awayPenaltiesTaken == 0)
      .accessibilityIdentifier("undoPenaltyButton")
    }
    .controlSize(.large)
    .font(.headline)
    .padding()
    .background(.bar)
  }

  private var isRepeatTap: Bool {
    guard let lastKickAt else { return false }
    return lastKickAt.duration(to: .now) < .milliseconds(325)
  }

  private func record(_ result: PenaltyAttemptDetails.Result, side: TeamSide, turn: UUID) {
    guard !isRepeatTap, matchViewModel.recordPenaltyAttempt(team: side, result: result, forTurn: turn)
    else { return }
    lastKickAt = .now
  }
}
