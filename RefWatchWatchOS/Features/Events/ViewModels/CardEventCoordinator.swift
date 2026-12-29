import Observation // Required for @Observable
import RefWatchCore
import SwiftUI

// Manages the entire card event flow in one place
@Observable @MainActor final class CardEventCoordinator {
  enum Step: Equatable {
    case recipient
    case playerNumber(CardRecipientType)
    case teamOfficial
    case reason(isTeamOfficial: Bool)
    case complete
  }

  var currentStep: Step = .recipient
  var cardType: CardDetails.CardType
  var selectedTeam: TeamDetailsView.TeamType
  var selectedRecipient: CardRecipientType?
  var selectedPlayer: PlayerSelectionResult?
  var selectedOfficial: TeamOfficialSelectionResult?
  var selectedReason: MisconductReason?

  private let matchViewModel: MatchViewModel

  init(
    cardType: CardDetails.CardType,
    team: TeamDetailsView.TeamType,
    matchViewModel: MatchViewModel)
  {
    self.cardType = cardType
    self.selectedTeam = team
    self.matchViewModel = matchViewModel
  }

  func handleRecipientSelection(_ recipient: CardRecipientType) {
    self.selectedRecipient = recipient
    switch recipient {
    case .player:
      self.currentStep = .playerNumber(recipient)
    case .teamOfficial:
      self.currentStep = .teamOfficial
    }
  }

  func handlePlayerSelection(_ selection: PlayerSelectionResult) {
    self.selectedPlayer = selection
    self.currentStep = .reason(isTeamOfficial: false)
  }

  func handleTeamOfficial(_ selection: TeamOfficialSelectionResult) {
    self.selectedOfficial = selection
    self.currentStep = .reason(isTeamOfficial: true)
  }

  func handleReason(_ reason: MisconductReason) {
    self.selectedReason = reason
    self.recordCard()
    self.currentStep = .complete
  }

  private func recordCard() {
    guard let reason = selectedReason else { return }

    let recipientType: CardRecipientType = self.selectedRecipient ?? .player
    let team: TeamSide = self.selectedTeam == .home ? .home : .away

    self.matchViewModel.recordCard(
      team: team,
      cardType: self.cardType,
      recipientType: recipientType,
      playerNumber: self.selectedPlayer?.number,
      playerName: self.selectedPlayer?.name,
      officialRole: self.selectedOfficial?.officialRole,
      officialRoleLabel: self.selectedOfficial?.officialRoleLabel,
      officialName: self.selectedOfficial?.officialName,
      reason: reason.displayText,
      reasonCode: reason.code,
      reasonTitle: reason.title)
  }

  /// Resets the coordinator to its initial state.
  /// Called when CardEventFlow appears to ensure fresh state on each presentation.
  func resetToInitialState() {
    self.currentStep = .recipient
    self.selectedRecipient = nil
    self.selectedPlayer = nil
    self.selectedOfficial = nil
    self.selectedReason = nil
  }

  var playerSelectionOptions: [PlayerSelectionOption] {
    guard let match = self.matchViewModel.currentMatch else { return [] }

    switch MatchParticipantSelectionResolver.resolveCardPlayers(
      match: match,
      team: self.teamSide,
      libraryTeams: self.matchViewModel.participantLibraryTeams,
      events: self.matchViewModel.matchEvents)
    {
    case let .savedSheet(players), let .legacyLibrary(players):
      return players.map(PlayerSelectionOption.init(player:))
    case .manualOnly:
      return []
    }
  }

  var officialSelectionOptions: [TeamOfficialSelectionOption] {
    guard let match = self.matchViewModel.currentMatch else { return [] }

    switch MatchParticipantSelectionResolver.resolveCardOfficials(match: match, team: self.teamSide) {
    case let .savedSheet(officials):
      return officials.map(TeamOfficialSelectionOption.init(official:))
    case .manualOnly:
      return []
    }
  }

  private var teamSide: TeamSide {
    self.selectedTeam == .home ? .home : .away
  }
}
