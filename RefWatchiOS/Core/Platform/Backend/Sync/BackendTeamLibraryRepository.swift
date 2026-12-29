import Combine
import Foundation
import RefWatchCore
import SwiftData

@MainActor
final class BackendTeamLibraryRepository: TeamLibraryStoring {
  private let store: SwiftDataTeamLibraryStore
  private let dateProvider: () -> Date
  private let sync: CollectionSyncQueue<TeamRecord>

  init(
    store: SwiftDataTeamLibraryStore,
    authStateProvider: AuthStateProviding,
    api: TeamRemoteServing,
    diagnosticsNotifications: NotificationCenter = .default,
    dateProvider: @escaping () -> Date = Date.init)
  {
    self.store = store
    self.dateProvider = dateProvider
    sync = CollectionSyncQueue(
      store: CollectionSyncStore(
        component: "team_library", context: store.context,
        find: store.fetchTeam(id:), publish: store.publishChanges),
      auth: authStateProvider, notifications: diagnosticsNotifications, dateProvider: dateProvider)
    sync.start(
      upload: { [weak self] record, owner in
        guard let self else { throw CancellationError() }
        let bundle = self.makeBundleRequest(for: record, ownerUUID: owner)
        return try await api.syncTeamBundle(bundle).updatedAt
      },
      delete: { id in try await api.deleteTeam(teamId: id) },
      pull: { [weak self] owner, cursor in
        let rows = try await api.fetchTeams(ownerId: owner, updatedAfter: cursor)
        try self?.merge(rows, owner: owner)
      })
  }

  func refreshFromRemote() async throws {
    try await sync.refresh()
  }

  var changesPublisher: AnyPublisher<[TeamRecord], Never> { store.changesPublisher }

  func loadAllTeams() throws -> [TeamRecord] { try store.loadAllTeams() }
  func searchTeams(query: String) throws -> [TeamRecord] { try store.searchTeams(query: query) }

  func createTeam(name: String, shortName: String?, division: String?) throws -> TeamRecord {
    _ = try sync.requireOwner()
    let team = try sync.localChange { try store.createTeam(name: name, shortName: shortName, division: division) }
    sync.didSave(team.id)
    return team
  }

  func updateTeam(_ team: TeamRecord) throws {
    try sync.check(team)
    try sync.localChange { try store.updateTeam(team) }
    sync.didSave(team.id)
  }

  func deleteTeam(_ team: TeamRecord) throws {
    try sync.check(team)
    try sync.delete([team.id])
  }

  func addPlayer(to team: TeamRecord, name: String, number: Int?) throws -> PlayerRecord {
    try sync.check(team)
    let player = try sync.localChange { try store.addPlayer(to: team, name: name, number: number) }
    sync.didSave(team.id)
    return player
  }

  func updatePlayer(_ player: PlayerRecord) throws {
    guard let team = player.team else { throw BackendAPIError.invalidRequest }
    try sync.check(team)
    try sync.localChange { try store.updatePlayer(player) }
    sync.didSave(team.id)
  }

  func deletePlayer(_ player: PlayerRecord) throws {
    guard let team = player.team else { throw BackendAPIError.invalidRequest }
    try sync.check(team)
    try sync.localChange { try store.deletePlayer(player) }
    sync.didSave(team.id)
  }

  func addOfficial(to team: TeamRecord, name: String, roleRaw: String) throws -> TeamOfficialRecord {
    try sync.check(team)
    let official = try sync.localChange { try store.addOfficial(to: team, name: name, roleRaw: roleRaw) }
    sync.didSave(team.id)
    return official
  }

  func updateOfficial(_ official: TeamOfficialRecord) throws {
    guard let team = official.team else { throw BackendAPIError.invalidRequest }
    try sync.check(team)
    try sync.localChange { try store.updateOfficial(official) }
    sync.didSave(team.id)
  }

  func deleteOfficial(_ official: TeamOfficialRecord) throws {
    guard let team = official.team else { throw BackendAPIError.invalidRequest }
    try sync.check(team)
    try sync.localChange { try store.deleteOfficial(official) }
    sync.didSave(team.id)
  }

  private func merge(_ rows: [TeamRemoteContract.RemoteTeam], owner: UUID) throws {
    var players = Set<UUID>()
    var officials = Set<UUID>()
    for row in rows {
      guard row.members.allSatisfy({ $0.teamId == row.id && players.insert($0.id).inserted }),
            row.officials.allSatisfy({ $0.teamId == row.id && officials.insert($0.id).inserted }),
            row.tags.allSatisfy({ $0.teamId == row.id }) else { throw BackendAPIError.invalidResponse }
    }
    try sync.merge(rows,
      insert: { insertRemoteTeam($0) },
      update: { apply(remote: $0, to: $1, ownerUUID: owner) })
  }

  private func insertRemoteTeam(_ remote: TeamRemoteContract.RemoteTeam) {
    let team = TeamRecord(
      id: remote.team.id,
      name: remote.team.name,
      shortName: remote.team.shortName,
      division: remote.team.division,
      primaryColorHex: remote.team.primaryColorHex,
      secondaryColorHex: remote.team.secondaryColorHex,
      referenceKey: remote.team.referenceKey,
      ownerSupabaseId: remote.team.ownerId.uuidString,
      lastModifiedAt: remote.team.updatedAt,
      remoteUpdatedAt: remote.team.updatedAt,
      needsRemoteSync: false)

    for member in remote.members {
      let player = PlayerRecord(
        id: member.id,
        name: member.displayName,
        number: Int(member.jerseyNumber ?? ""),
        position: member.position,
        notes: member.notes,
        team: team)
      team.players.append(player)
      self.store.context.insert(player)
    }

    for official in remote.officials {
      let record = TeamOfficialRecord(
        id: official.id,
        name: official.displayName,
        roleRaw: official.role,
        phone: official.phone,
        email: official.email,
        team: team)
      team.officials.append(record)
      self.store.context.insert(record)
    }

    self.store.context.insert(team)
  }

  private func apply(remote: TeamRemoteContract.RemoteTeam, to team: TeamRecord, ownerUUID: UUID) {
    team.name = remote.team.name
    team.shortName = remote.team.shortName
    team.division = remote.team.division
    team.primaryColorHex = remote.team.primaryColorHex
    team.secondaryColorHex = remote.team.secondaryColorHex
    team.referenceKey = remote.team.referenceKey
    team.ownerSupabaseId = remote.team.ownerId.uuidString

    let existingPlayers = Dictionary(uniqueKeysWithValues: team.players.map { ($0.id, $0) })
    var retainedPlayers: [UUID: PlayerRecord] = [:]

    for member in remote.members {
      if let local = existingPlayers[member.id] {
        local.name = member.displayName
        local.number = Int(member.jerseyNumber ?? "")
        local.position = member.position
        local.notes = member.notes
        retainedPlayers[member.id] = local
      } else {
        let player = PlayerRecord(
          id: member.id,
          name: member.displayName,
          number: Int(member.jerseyNumber ?? ""),
          position: member.position,
          notes: member.notes,
          team: team)
        team.players.append(player)
        self.store.context.insert(player)
        retainedPlayers[member.id] = player
      }
    }

    team.players.removeAll { player in
      if retainedPlayers[player.id] != nil {
        return false
      }
      self.store.context.delete(player)
      return true
    }

    let existingOfficials = Dictionary(uniqueKeysWithValues: team.officials.map { ($0.id, $0) })
    var retainedOfficials: [UUID: TeamOfficialRecord] = [:]

    for official in remote.officials {
      if let local = existingOfficials[official.id] {
        local.name = official.displayName
        local.roleRaw = official.role
        local.phone = official.phone
        local.email = official.email
        retainedOfficials[official.id] = local
      } else {
        let record = TeamOfficialRecord(
          id: official.id,
          name: official.displayName,
          roleRaw: official.role,
          phone: official.phone,
          email: official.email,
          team: team)
        team.officials.append(record)
        self.store.context.insert(record)
        retainedOfficials[official.id] = record
      }
    }

    team.officials.removeAll { official in
      if retainedOfficials[official.id] != nil {
        return false
      }
      self.store.context.delete(official)
      return true
    }

    team.applyRemoteSyncMetadata(
      ownerId: ownerUUID.uuidString,
      remoteUpdatedAt: remote.team.updatedAt,
      synchronizedAt: self.dateProvider())
  }

  private func makeBundleRequest(for team: TeamRecord, ownerUUID: UUID) -> TeamRemoteContract.TeamBundleRequest {
    let teamInput = TeamRemoteContract.TeamInput(
      id: team.id,
      ownerId: ownerUUID,
      name: team.name,
      shortName: team.shortName,
      division: team.division,
      primaryColorHex: team.primaryColorHex,
      secondaryColorHex: team.secondaryColorHex,
      referenceKey: team.referenceKey)

    let memberInputs: [TeamRemoteContract.MemberInput] = team.players.map { player in
      TeamRemoteContract.MemberInput(
        id: player.id,
        teamId: team.id,
        displayName: player.name,
        jerseyNumber: player.number.map(String.init),
        role: nil,
        position: player.position,
        notes: player.notes,
        createdAt: nil)
    }

    let officialInputs: [TeamRemoteContract.OfficialInput] = team.officials.map { official in
      TeamRemoteContract.OfficialInput(
        id: official.id,
        teamId: team.id,
        displayName: official.name,
        role: official.roleRaw,
        phone: official.phone,
        email: official.email,
        createdAt: nil)
    }

    return TeamRemoteContract.TeamBundleRequest(
      team: teamInput,
      members: memberInputs,
      officials: officialInputs,
      tags: [])
  }
}

extension BackendTeamLibraryRepository: AggregateTeamApplying {
  func upsertTeam(from aggregate: AggregateSnapshotPayload.Team) throws {
    let owner = try sync.requireOwner()
    try sync.upsert(id: aggregate.id) {
      _ = try store.upsertFromAggregate(aggregate, ownerSupabaseId: owner.uuidString)
    }
  }

  func deleteTeam(id: UUID) throws {
    try sync.delete([id])
  }
}
