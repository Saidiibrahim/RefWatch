import Combine
import RefWatchCore
import SwiftData
import XCTest
@testable import RefWatchiOS

@MainActor
final class BackendCollectionCursorTests: XCTestCase {
  private let ownerId = UUID(uuidString: "0190F8F4-5914-7B6C-9D6A-469A29F94001")!
  private let cachedAt = Date(timeIntervalSince1970: 1_000)
  private let remoteChangeAt = Date(timeIntervalSince1970: 2_000)
  private let pushReceiptAt = Date(timeIntervalSince1970: 3_000)

  func testTeamPushReceiptDoesNotAdvanceCollectionCursorPastEarlierTombstone() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let schema = Schema([TeamRecord.self, PlayerRecord.self, TeamOfficialRecord.self, PendingCollectionDeletion.self])
    let container = try makeContainer(schema)
    let store = SwiftDataTeamLibraryStore(container: container, auth: auth)
    let victimId = UUID()
    let victim = TeamRecord(
      id: victimId,
      name: "Deleted elsewhere",
      ownerSupabaseId: ownerId.uuidString,
      lastModifiedAt: cachedAt,
      remoteUpdatedAt: cachedAt,
      needsRemoteSync: false)
    store.context.insert(victim)
    try store.context.save()
    _ = try store.createTeam(name: "Local push", shortName: nil, division: nil)

    let tombstone = TeamRemoteContract.RemoteTeam(
      team: .init(
        id: victimId,
        ownerId: ownerId,
        name: "Deleted elsewhere",
        shortName: nil,
        division: nil,
        primaryColorHex: nil,
        secondaryColorHex: nil,
        referenceKey: nil,
        createdAt: cachedAt,
        updatedAt: remoteChangeAt,
        deletedAt: remoteChangeAt),
      members: [],
      officials: [],
      tags: [])
    let api = TeamCursorRemoteSpy(pushReceiptAt: pushReceiptAt, tombstone: tombstone)
    let repository = BackendTeamLibraryRepository(
      store: store,
      authStateProvider: auth,
      api: api)

    try await waitUntil {
      !api.fetchCursors.isEmpty && (try? store.fetchTeam(id: victimId)) == nil
    }

    XCTAssertEqual(api.fetchCursors.first!, BackendQuery.initialCollectionSyncFloor)
    XCTAssertNil(try store.fetchTeam(id: victimId))
    withExtendedLifetime(repository) {}
  }

  func testSchedulePushReceiptDoesNotAdvanceCollectionCursorPastEarlierTombstone() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let schema = Schema([
      ScheduledMatchRecord.self,
      PendingCollectionDeletion.self,
      TeamRecord.self,
      PlayerRecord.self,
      TeamOfficialRecord.self
    ])
    let container = try makeContainer(schema)
    let store = SwiftDataScheduleStore(container: container, auth: auth)
    let victimId = UUID()
    try store.save(ScheduledMatch(
      id: victimId,
      homeTeam: "Deleted",
      awayTeam: "Elsewhere",
      kickoff: cachedAt,
      ownerSupabaseId: ownerId.uuidString,
      remoteUpdatedAt: cachedAt,
      needsRemoteSync: false))
    try store.save(ScheduledMatch(
      homeTeam: "Local",
      awayTeam: "Push",
      kickoff: cachedAt,
      ownerSupabaseId: ownerId.uuidString,
      needsRemoteSync: true))

    let tombstone = ScheduleRemoteContract.RemoteScheduledMatch(
      id: victimId,
      ownerId: ownerId,
      homeTeamName: "Deleted",
      awayTeamName: "Elsewhere",
      kickoffAt: cachedAt,
      status: .scheduled,
      competitionId: nil,
      competitionName: nil,
      venueId: nil,
      venueName: nil,
      homeTeamId: nil,
      awayTeamId: nil,
      homeMatchSheet: nil,
      awayMatchSheet: nil,
      notes: nil,
      sourceDeviceId: nil,
      createdAt: cachedAt,
      updatedAt: remoteChangeAt,
      deletedAt: remoteChangeAt)
    let api = ScheduleCursorRemoteSpy(pushReceiptAt: pushReceiptAt, tombstone: tombstone)
    let repository = BackendScheduleRepository(
      store: store,
      authStateProvider: auth,
      api: api,
      pullInterval: 3_600)

    try await waitUntil {
      !api.fetchCursors.isEmpty && (try? store.record(id: victimId)) == nil
    }

    XCTAssertEqual(api.fetchCursors.first!, BackendQuery.initialCollectionSyncFloor)
    XCTAssertNil(try store.record(id: victimId))
    withExtendedLifetime(repository) {}
  }

  func testSchedulePullOverlapRetrievesLateCommitWithoutDirtyOrEqualReplayChurn() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let schema = Schema([
      ScheduledMatchRecord.self,
      PendingCollectionDeletion.self,
      TeamRecord.self,
      PlayerRecord.self,
      TeamOfficialRecord.self
    ])
    let container = try makeContainer(schema)
    let store = SwiftDataScheduleStore(container: container, auth: auth)
    let highWatermarkAt = Date(timeIntervalSince1970: 10_000)
    let lateCommitAt = highWatermarkAt.addingTimeInterval(
      -(BackendQuery.collectionSafetyOverlap / 2))
    let highWatermark = remoteSchedule(
      id: UUID(),
      home: "High",
      away: "Watermark",
      updatedAt: highWatermarkAt)
    let lateCommit = remoteSchedule(
      id: UUID(),
      home: "Late",
      away: "Commit",
      updatedAt: lateCommitAt)
    let api = ScheduleReplayRemoteSpy(
      highWatermark: highWatermark,
      lateCommit: lateCommit)
    let repository = BackendScheduleRepository(
      store: store,
      authStateProvider: auth,
      api: api,
      pullInterval: 3_600)

    try await waitUntil {
      api.fetchCursors.count == 1 && (try? store.record(id: highWatermark.id)) != nil
    }
    XCTAssertEqual(api.fetchCursors[0], BackendQuery.initialCollectionSyncFloor)

    try await repository.refreshFromRemote()
    try await waitUntil {
      api.fetchCursors.count >= 2 && (try? store.record(id: lateCommit.id)) != nil
    }
    XCTAssertEqual(
      api.fetchCursors[1],
      highWatermarkAt.addingTimeInterval(-BackendQuery.collectionSafetyOverlap))
    XCTAssertNotNil(try store.record(id: lateCommit.id))

    let dirtyActiveId = UUID()
    let dirtyTombstoneId = UUID()
    try store.save(ScheduledMatch(
      id: dirtyActiveId,
      homeTeam: "Local dirty active",
      awayTeam: "Must win",
      kickoff: cachedAt,
      ownerSupabaseId: ownerId.uuidString,
      remoteUpdatedAt: cachedAt,
      needsRemoteSync: true))
    try store.save(ScheduledMatch(
      id: dirtyTombstoneId,
      homeTeam: "Local dirty tombstone",
      awayTeam: "Must survive",
      kickoff: cachedAt,
      ownerSupabaseId: ownerId.uuidString,
      remoteUpdatedAt: cachedAt,
      needsRemoteSync: true))
    api.replayRows = [
      highWatermark,
      lateCommit,
      remoteSchedule(
        id: dirtyActiveId,
        home: "Remote must not overwrite",
        away: "Dirty local",
        updatedAt: highWatermarkAt.addingTimeInterval(1)),
      remoteSchedule(
        id: dirtyTombstoneId,
        home: "Remote tombstone",
        away: "Dirty local",
        updatedAt: highWatermarkAt.addingTimeInterval(1),
        deletedAt: highWatermarkAt.addingTimeInterval(1)),
    ]

    var publishedSnapshots = 0
    let changes = repository.changesPublisher
      .dropFirst()
      .sink { _ in publishedSnapshots += 1 }
    try await repository.refreshFromRemote()

    let dirtyActive = try XCTUnwrap(store.record(id: dirtyActiveId))
    XCTAssertEqual(dirtyActive.homeName, "Local dirty active")
    XCTAssertTrue(dirtyActive.needsRemoteSync)
    let dirtyTombstone = try XCTUnwrap(store.record(id: dirtyTombstoneId))
    XCTAssertEqual(dirtyTombstone.homeName, "Local dirty tombstone")
    XCTAssertTrue(dirtyTombstone.needsRemoteSync)
    XCTAssertEqual(publishedSnapshots, 0)
    changes.cancel()
    withExtendedLifetime(repository) {}
  }

  func testMatchPushAndRestoredPerRecordTimestampsDoNotAdvanceCollectionCursorPastTombstone() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let schema = Schema([CompletedMatchRecord.self])
    let container = try makeContainer(schema)
    let store = SwiftDataMatchHistoryStore(container: container, auth: auth)
    let victim = completedMatch(home: "Deleted", away: "Elsewhere")
    let acknowledged = completedMatch(home: "Already", away: "Acknowledged")
    let dirty = completedMatch(home: "Local", away: "Push")
    try store.save(victim)
    try store.save(acknowledged)
    try store.save(dirty)
    let victimRecord = try XCTUnwrap(store.fetchRecord(id: victim.id))
    victimRecord.needsRemoteSync = false
    victimRecord.remoteUpdatedAt = cachedAt
    let acknowledgedRecord = try XCTUnwrap(store.fetchRecord(id: acknowledged.id))
    acknowledgedRecord.needsRemoteSync = false
    acknowledgedRecord.remoteUpdatedAt = pushReceiptAt.addingTimeInterval(1_000)
    try store.context.save()

    let tombstone = remoteMatchTombstone(id: victim.id)
    let api = MatchCursorRemoteSpy(pushReceiptAt: pushReceiptAt, tombstone: tombstone)
    let repository = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: api,
      backlog: EmptyMatchBacklog(),
      dateProvider: { Date(timeIntervalSince1970: 10_000) },
      pullInterval: 3_600,
      initialBackoff: 0,
      maxBackoff: 0)

    try await waitUntil {
      !api.fetchCursors.isEmpty && (try? store.fetchRecord(id: victim.id)?.deletedAt) == self.remoteChangeAt
    }

    XCTAssertEqual(api.fetchCursors.first!, BackendQuery.initialCollectionSyncFloor)
    XCTAssertEqual(try store.fetchRecord(id: victim.id)?.deletedAt, remoteChangeAt)
    XCTAssertNil(try repository.saveWatchResultIfAbsent(victim))
    XCTAssertFalse(try repository.loadAll().map(\.id).contains(victim.id))
    XCTAssertNotNil(try store.fetchRecord(id: acknowledged.id))
    withExtendedLifetime(repository) {}
  }

  func testMatchPull_replaysNewerEditDeferredWhileUploadReceiptWasInFlight() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = try SwiftDataMatchHistoryStore(
      container: makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let local = self.completedMatch(home: "Local", away: "Away")
    try store.save(local)
    let otherID = UUID()
    let newest = self.remoteChangeAt.addingTimeInterval(BackendQuery.collectionSafetyOverlap + 60)
    let remote = MatchQueueRemoteSpy()
    let receipts = AsyncStream<Date>.makeStream()
    defer { receipts.continuation.finish() }
    remote.uploadReceipts = receipts.stream
    remote.remoteBundles = [
      self.remoteMatch(id: local.id, updatedAt: self.remoteChangeAt),
      self.remoteMatch(id: otherID, updatedAt: newest),
    ]
    let repository = BackendMatchHistoryRepository(
      store: store, authStateProvider: auth, api: remote, backlog: EmptyMatchBacklog(), pullInterval: 3600)

    try await waitUntil {
      remote.uploads.count == 1 && (try? store.fetchRecord(id: otherID)?.remoteUpdatedAt) == newest
    }
    let record = try XCTUnwrap(store.fetchRecord(id: local.id))
    XCTAssertTrue(record.needsRemoteSync)
    XCTAssertEqual(record.homeTeam, "Local")

    receipts.continuation.yield(self.cachedAt)
    try await self.waitUntil { !record.needsRemoteSync && record.remoteUpdatedAt == self.cachedAt }
    XCTAssertTrue(repository.requestManualSync())
    try await self.waitUntil { remote.fetchCursors.count == 2 }
    XCTAssertEqual(remote.fetchCursors[1], BackendQuery.collectionPullCursor(from: self.remoteChangeAt))
    try await self.waitUntil { record.remoteUpdatedAt == self.remoteChangeAt }
    XCTAssertEqual(record.homeTeam, "Edited elsewhere")
    XCTAssertEqual(try store.fetchRecord(id: otherID)?.remoteUpdatedAt, newest)

    XCTAssertTrue(repository.requestManualSync())
    try await self.waitUntil { remote.fetchCursors.count == 3 }
    XCTAssertEqual(remote.fetchCursors[2], BackendQuery.collectionPullCursor(from: newest))
    XCTAssertEqual(remote.uploads.count, 1)
  }

  func testRemoteTombstonePreventsDelayedWatchResultOnFreshPhone() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = SwiftDataMatchHistoryStore(
      container: try makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let snapshot = completedMatch(home: "Deleted", away: "Elsewhere")
    let remote = MatchQueueRemoteSpy()
    remote.remoteBundles = [remoteMatchTombstone(id: snapshot.id)]
    let repository = BackendMatchHistoryRepository(
      store: store, authStateProvider: auth, api: remote, backlog: EmptyMatchBacklog())
    try await waitUntil { (try? store.fetchRecord(id: snapshot.id)?.deletedAt) == self.remoteChangeAt }
    XCTAssertNil(try repository.saveWatchResultIfAbsent(snapshot))
    XCTAssertTrue(try repository.loadAll().isEmpty)
    XCTAssertTrue(remote.uploads.isEmpty)
  }

  func testServerDeletionIntentRetainsUnsentResultWithoutShowingOrResendingIt() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = SwiftDataMatchHistoryStore(
      container: try makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let snapshot = completedMatch(home: "Deleted", away: "Elsewhere")
    let remote = MatchQueueRemoteSpy()
    remote.rejectAsDeleted = true
    let repository = BackendMatchHistoryRepository(
      store: store, authStateProvider: auth, api: remote, backlog: EmptyMatchBacklog())
    try repository.save(snapshot)
    try await waitUntil { (try? store.fetchRecord(id: snapshot.id)?.deletedAt) != nil }
    let record = try XCTUnwrap(store.fetchRecord(id: snapshot.id))
    XCTAssertFalse(record.needsRemoteSync)
    XCTAssertEqual(SwiftDataMatchHistoryStore.decode(record.payload)?.id, snapshot.id)
    XCTAssertNil(try repository.saveWatchResultIfAbsent(snapshot))
    XCTAssertTrue(try repository.loadAll().isEmpty)
    let recovery = try XCTUnwrap(repository.recoverySummaries().first)
    XCTAssertEqual(recovery.id, snapshot.id)
    XCTAssertEqual(recovery.reason, .removedOnline)
    XCTAssertEqual(remote.uploads.count, 1)
  }

  func testVersionConflictPersistsForOwnerAndExportsWithoutChangingDraft() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let schema = Schema([CompletedMatchRecord.self])
    let config = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("history.store"))
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    func openStore() throws -> SwiftDataMatchHistoryStore {
      SwiftDataMatchHistoryStore(container: try ModelContainer(for: schema, configurations: [config]), auth: auth)
    }

    let remote = MatchQueueRemoteSpy()
    remote.rejectVersionConflict = true
    let notifications = NotificationCenter()
    let diagnostics = SyncDiagnosticsCenter(center: notifications)
    var store = try openStore()
    var repository: BackendMatchHistoryRepository? = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: remote,
      backlog: EmptyMatchBacklog(),
      diagnosticsNotifications: notifications)
    let match = Match(homeTeam: "Home", awayTeam: "Away")
    let event = MatchEventRecord(
      id: UUID(),
      timestamp: cachedAt,
      actualTime: cachedAt,
      matchTime: "0:00",
      period: 1,
      eventType: .kickOff,
      team: nil,
      details: .general)
    let snapshot = CompletedMatch(completedAt: cachedAt, match: match, events: [event], ownerId: ownerId.uuidString)
    try XCTUnwrap(repository).save(snapshot)
    try await waitUntil { (try? store.fetchRecord(id: snapshot.id)?.recoveryReason) != nil }
    XCTAssertEqual(diagnostics.lastErrorMessage, "A newer result is online. Open History to review your saved copy.")
    XCTAssertEqual(diagnostics.lastErrorContext, "match_history.sync")
    XCTAssertFalse(try XCTUnwrap(diagnostics.lastErrorMessage).contains(snapshot.id.uuidString))
    let original = try XCTUnwrap(store.fetchRecord(id: snapshot.id))
    let draft = original.payload
    let pending = try XCTUnwrap(original.pendingUpload)
    repository = nil
    store = try openStore()
    let otherID = UUID()
    let newest = self.remoteChangeAt.addingTimeInterval(BackendQuery.collectionSafetyOverlap + 60)
    remote.remoteBundles = [
      self.remoteMatch(id: snapshot.id, updatedAt: self.remoteChangeAt),
      self.remoteMatch(id: otherID, updatedAt: newest),
    ]
    let reopened = BackendMatchHistoryRepository(
      store: store, authStateProvider: auth, api: remote, backlog: EmptyMatchBacklog())
    try await self.waitUntil { (try? store.fetchRecord(id: otherID)?.remoteUpdatedAt) == newest }
    let fetches = remote.fetchCursors.count
    XCTAssertTrue(reopened.requestManualSync())
    try await self.waitUntil { remote.fetchCursors.count > fetches }
    XCTAssertEqual(remote.fetchCursors[fetches], BackendQuery.collectionPullCursor(from: newest))
    XCTAssertEqual(remote.uploads.count, 1)
    let recovery = try XCTUnwrap(reopened.recoverySummaries().first)
    XCTAssertEqual(recovery.id, snapshot.id)
    XCTAssertEqual(recovery.reason, .newerOnlineResult)
    XCTAssertEqual(recovery.eventCount, 1)
    XCTAssertThrowsError(try reopened.save(snapshot))
    try reopened.wipeAll()

    let session = try XCTUnwrap(reopened.recoverySession)
    let exported = try reopened.recoveryExport(id: snapshot.id, session: session)
    let exportedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: exported) as? [String: Any])
    XCTAssertNil(exportedJSON["ownerId"])
    XCTAssertNil(exportedJSON["pendingUpload"])
    let decoded = try XCTUnwrap(SwiftDataMatchHistoryStore.decode(exported))
    XCTAssertEqual(decoded.id, snapshot.id)
    XCTAssertEqual(decoded.events, [event])
    let retained = try XCTUnwrap(store.fetchRecord(id: snapshot.id))
    XCTAssertEqual(retained.payload, draft)
    XCTAssertEqual(retained.pendingUpload, pending)

    auth.setOwner(UUID())
    XCTAssertTrue(try reopened.recoverySummaries().isEmpty)
    XCTAssertThrowsError(try reopened.recoveryExport(id: snapshot.id, session: session))
  }

  private func remoteMatchTombstone(id: UUID) -> MatchRemoteContract.RemoteMatchBundle {
    self.remoteMatch(id: id, updatedAt: self.remoteChangeAt, deletedAt: self.remoteChangeAt)
  }

  private func remoteMatch(id: UUID, updatedAt: Date, deletedAt: Date? = nil) -> MatchRemoteContract.RemoteMatchBundle {
    return MatchRemoteContract.RemoteMatchBundle(
      match: .init(
        id: id,
        ownerId: ownerId,
        status: "completed",
        startedAt: cachedAt,
        completedAt: cachedAt,
        durationSeconds: 5_400,
        numberOfPeriods: 2,
        regulationMinutes: 90,
        halfTimeMinutes: 15,
        competitionId: nil,
        competitionName: nil,
        venueId: nil,
        venueName: nil,
        homeTeamId: nil,
        homeTeamName: deletedAt == nil ? "Edited elsewhere" : "Deleted",
        awayTeamId: nil,
        awayTeamName: "Elsewhere",
        extraTimeEnabled: false,
        extraTimeHalfMinutes: nil,
        penaltiesEnabled: false,
        penaltyInitialRounds: 5,
        homeScore: 0,
        awayScore: 0,
        finalScore: nil,
        sourceDeviceId: nil,
        updatedAt: updatedAt,
        deletedAt: deletedAt),
      periods: [],
      events: [],
      metrics: nil)
  }

  func testScheduledMatchLostAcknowledgementReusesExactOperationAfterReopeningStore() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let schema = Schema([CompletedMatchRecord.self])
    let config = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("history.store"))
    func openStore() throws -> SwiftDataMatchHistoryStore {
      SwiftDataMatchHistoryStore(container: try ModelContainer(for: schema, configurations: [config]), auth: auth)
    }

    var store = try openStore()
    let remote = LostReceiptRemote()
    var repository: BackendMatchHistoryRepository? = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: remote,
      backlog: EmptyMatchBacklog(),
      pullInterval: 3_600,
      initialBackoff: 3_600,
      maxBackoff: 3_600)
    try await waitUntil { remote.ready }

    let schedule = UUID(uuidString: "0190F8F4-5914-7B6C-9D6A-469A29F94699")!
    var match = Match(scheduledMatchId: schedule, homeTeam: "Home", awayTeam: "Away")
    let start = Date(timeIntervalSince1970: 1_784_541_600)
    match.startTime = start
    match.homeScore = 1
    match.awayYellowCards = 1
    match.homeSubs = 2
    let goal = GoalDetails(goalType: .regular, playerNumber: 9, playerName: nil)
    let card = CardDetails(
      cardType: .yellow,
      recipientType: .player,
      playerNumber: 2,
      playerName: nil,
      officialRole: nil,
      reason: "Dissent")
    let subs = [(7, 14), (8, 15)].map {
      SubstitutionDetails(playerOut: $0.0, playerIn: $0.1, playerOutName: nil, playerInName: nil)
    }
    func event(_ suffix: Int, _ minute: Int, _ type: MatchEventType, _ side: TeamSide, _ details: EventDetails)
      -> MatchEventRecord
    {
      let date = start.addingTimeInterval(TimeInterval((minute + (minute > 45 ? 15 : 0)) * 60))
      let id = UUID(uuidString: "0190F8F4-5914-7B6C-9D6A-469A29F9E00\(suffix)")!
      return MatchEventRecord(
        id: id,
        timestamp: date,
        actualTime: date,
        matchTime: "\(minute):00",
        period: minute > 45 ? 2 : 1,
        eventType: type,
        team: side,
        details: details)
    }
    let events = [
      event(1, 12, .goal(goal), .home, .goal(goal)),
      event(2, 29, .card(card), .away, .card(card)),
    ] + subs.enumerated().map { event(4 - $0.offset, 64, .substitution($0.element), .home, .substitution($0.element)) }
    let snapshot = CompletedMatch(
      id: UUID(uuidString: "0190F8F4-5914-7B6C-9D6A-469A29F9E000")!,
      completedAt: start.addingTimeInterval(105 * 60),
      match: match,
      events: events,
      ownerId: ownerId.uuidString)
    try XCTUnwrap(repository).save(snapshot)
    try await waitUntil { remote.uploads.count == 1 }
    XCTAssertNotNil(try store.fetchRecord(id: snapshot.id)?.pendingUpload)
    repository = nil
    store = try openStore()
    repository = BackendMatchHistoryRepository(
      store: store, authStateProvider: auth, api: remote, backlog: EmptyMatchBacklog())
    try await waitUntil {
      remote.uploads.count == 2 && (try? store.fetchRecord(id: snapshot.id)?.needsRemoteSync) == false
    }
    XCTAssertEqual(remote.uploads.first, remote.uploads.last)
    XCTAssertEqual(try store.loadAll().first?.scheduledMatchId, schedule)
    XCTAssertNil(try store.fetchRecord(id: snapshot.id)?.pendingUpload)
    for (index, upload) in remote.uploads.enumerated() {
      let request = upload.request
      XCTAssertEqual(request.match.id, snapshot.id)
      XCTAssertEqual(request.match.scheduledMatchId, schedule)
      XCTAssertEqual(request.events.map(\.id), events.map(\.id))
      XCTAssertEqual(request.periods.map(\.index), [1, 2])
      let encoder = BackendAPIClient.makeEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let data = try encoder.encode(request)
      let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      XCTAssertTrue(object["base_updated_at"] is NSNull)
      let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
      attachment.name = "refwatch-scheduled-upload-\(index + 1).json"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    withExtendedLifetime(repository) {}
  }

  func testEditAfterLostAcknowledgementUsesNewOperationWithPreviouslySavedVersion() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = SwiftDataMatchHistoryStore(
      container: try makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let remote = LostReceiptRemote()
    let repository = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: remote,
      backlog: EmptyMatchBacklog(),
      initialBackoff: 3_600,
      maxBackoff: 3_600)
    let snapshot = completedMatch(home: "Home", away: "Away")
    try repository.save(snapshot)
    try await waitUntil { remote.uploads.count == 1 }
    var edited = snapshot
    edited.match.homeScore = 2
    try repository.save(edited)
    XCTAssertTrue(repository.requestManualSync())
    try await waitUntil { remote.uploads.count == 3 }
    let uploads = remote.uploads
    XCTAssertEqual(uploads[0], uploads[1])
    XCTAssertNotEqual(uploads[1].id, uploads[2].id)
    XCTAssertEqual(uploads[2].request.baseUpdatedAt, "2026-12-29T03:58:20.123Z")
    XCTAssertEqual(uploads[2].request.match.homeScore, 2)
    XCTAssertEqual(uploads[0].request.periods.map(\.id), uploads[2].request.periods.map(\.id))
    XCTAssertFalse(try XCTUnwrap(store.fetchRecord(id: snapshot.id)).needsRemoteSync)
    withExtendedLifetime(repository) {}
  }

  func testAccountChangesDoNotUploadOrEraseAnotherOwnersPendingMatch() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = SwiftDataMatchHistoryStore(
      container: try makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let remote = LostReceiptRemote()
    let repository = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: remote,
      backlog: EmptyMatchBacklog(),
      initialBackoff: 3_600,
      maxBackoff: 3_600)
    let snapshot = completedMatch(home: "Home", away: "Away")
    try repository.save(snapshot)
    try await waitUntil { remote.uploads.count == 1 }

    auth.setOwner(nil)
    XCTAssertTrue(try repository.loadAll().isEmpty)
    auth.setOwner(UUID())
    XCTAssertThrowsError(try repository.save(snapshot))
    XCTAssertThrowsError(try repository.delete(id: snapshot.id))
    XCTAssertTrue(try repository.loadAll().isEmpty)
    XCTAssertEqual(remote.uploads.count, 1)
    XCTAssertNotNil(try store.fetchRecord(id: snapshot.id)?.pendingUpload)

    auth.setOwner(ownerId)
    XCTAssertTrue(repository.requestManualSync())
    try await waitUntil { remote.uploads.count == 2 }
    XCTAssertEqual(remote.uploads[0], remote.uploads[1])
    XCTAssertEqual(try repository.loadAll().map(\.id), [snapshot.id])
    withExtendedLifetime(repository) {}
  }

  func testUnavailableScheduleKeepsLinkAndLetsAnUnrelatedMatchSync() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = SwiftDataMatchHistoryStore(
      container: try makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let remote = MatchQueueRemoteSpy()
    remote.waitingForSchedule = true
    let repository = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: remote,
      backlog: EmptyMatchBacklog(),
      initialBackoff: 3_600,
      maxBackoff: 3_600)
    let schedule = UUID()
    var linked = completedMatch(home: "Scheduled", away: "Away")
    linked.scheduledMatchId = schedule
    try repository.save(linked)
    try await waitUntil { remote.uploads.count == 1 }

    let standalone = completedMatch(home: "Standalone", away: "Away")
    try repository.save(standalone)
    try await waitUntil { (try? store.fetchRecord(id: standalone.id)?.needsRemoteSync) == false }
    XCTAssertNotNil(try store.fetchRecord(id: linked.id)?.pendingUpload)
    XCTAssertEqual(remote.uploads[1].request.match.id, standalone.id)

    remote.waitingForSchedule = false
    XCTAssertTrue(repository.requestManualSync())
    try await waitUntil { (try? store.fetchRecord(id: linked.id)?.needsRemoteSync) == false }
    XCTAssertEqual(remote.uploads.count, 3)
    XCTAssertEqual(remote.uploads[0], remote.uploads[2])
    XCTAssertEqual(remote.uploads[2].request.match.scheduledMatchId, schedule)
    withExtendedLifetime(repository) {}
  }

  func testDeleteAfterLostAcknowledgementDoesNotResaveCompletedMatch() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = SwiftDataMatchHistoryStore(
      container: try makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let remote = MatchQueueRemoteSpy()
    remote.loseFirstAcknowledgement = true
    remote.loseFirstDeleteAcknowledgement = true
    var repository: BackendMatchHistoryRepository? = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: remote,
      backlog: EmptyMatchBacklog(),
      initialBackoff: 3_600,
      maxBackoff: 3_600)
    let deleted = completedMatch(home: "Deleted", away: "Away")
    try XCTUnwrap(repository).save(deleted)
    try await waitUntil { remote.uploads.count == 1 }
    try XCTUnwrap(repository).delete(id: deleted.id)
    XCTAssertTrue(try XCTUnwrap(repository).loadAll().isEmpty)
    try await waitUntil { remote.deletedIDs.count == 1 }
    XCTAssertEqual(try store.fetchRecord(id: deleted.id)?.needsRemoteDeletion, true)
    repository = BackendMatchHistoryRepository(
      store: store, authStateProvider: auth, api: remote, backlog: EmptyMatchBacklog())
    try await waitUntil { (try? store.fetchRecord(id: deleted.id)?.needsRemoteDeletion) == false }
    XCTAssertEqual(remote.uploads.count, 1)
    XCTAssertEqual(remote.deletedIDs, [deleted.id, deleted.id])
    XCTAssertThrowsError(try XCTUnwrap(repository).save(deleted))
    XCTAssertNil(try XCTUnwrap(repository).saveWatchResultIfAbsent(deleted))
    XCTAssertTrue(try XCTUnwrap(repository).loadAll().isEmpty)
  }

  func testFreshPullKeepsFixtureAndWireEventOrder() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let store = SwiftDataMatchHistoryStore(
      container: try makeContainer(Schema([CompletedMatchRecord.self])), auth: auth)
    let id = UUID()
    let fixture = UUID()
    let first = UUID()
    let second = UUID()
    let date = "2026-12-29T03:58:20.123Z"
    let response: [[String: Any]] = [[
      "match": [
        "id": id.uuidString, "owner_id": ownerId.uuidString, "status": "completed",
        "scheduled_match_id": fixture.uuidString, "completed_at": date, "updated_at": date,
        "number_of_periods": 2, "home_team_name": "Home", "away_team_name": "Away",
        "extra_time_enabled": false, "penalties_enabled": false, "penalty_initial_rounds": 5,
        "home_score": 0, "away_score": 0,
      ],
      "periods": [],
      "events": [first, second].enumerated().map { sequence, eventID in
        [
          "id": eventID.uuidString, "match_id": id.uuidString, "occurred_at": date,
          "period_index": 2, "clock_seconds": 3_600, "sequence": sequence,
          "match_time_label": "60:00", "event_type": "substitution", "team_side": "home",
        ] as [String: Any]
      },
    ]]
    let transport = MatchPullHTTPTransport(body: try JSONSerialization.data(withJSONObject: response))
    let client = BackendAPIClient(baseURL: URL(string: "https://example.test")!,
                                  tokenProvider: MatchPullTokenProvider(),
                                  transport: transport)
    let repository = BackendMatchHistoryRepository(
      store: store,
      authStateProvider: auth,
      api: BackendMatchRepositoryAPI(client: client),
      backlog: EmptyMatchBacklog())
    try await waitUntil { (try? store.fetchRecord(id: id)) != nil }
    let loaded = try XCTUnwrap(repository.loadAll().first)
    XCTAssertEqual(loaded.scheduledMatchId, fixture)
    XCTAssertEqual(loaded.events.map(\.id), [first, second])
    XCTAssertEqual(loaded.events.first?.actualTime, loaded.events.last?.actualTime)
  }

  func testJournalTombstoneRemovesCachedEntryAndRejectsStaleBoundaryReplay() async throws {
    let auth = CollectionCursorAuthStub(ownerId: ownerId)
    let id = UUID()
    let matchId = UUID()
    let activeDate = "2026-12-29T03:58:20.123Z"
    let deletedDate = "2026-12-29T03:58:21.123Z"
    let active = [
      "id": id.uuidString, "match_id": matchId.uuidString, "owner_id": ownerId.uuidString,
      "created_at": activeDate, "updated_at": activeDate, "overall": "Synthetic journal entry",
    ]
    let tombstone = active.merging(["updated_at": deletedDate, "deleted_at": deletedDate]) { _, new in new }
    let transport = JournalCursorHTTPTransport(rows: [active])
    let client = BackendAPIClient(baseURL: URL(string: "https://example.test")!,
                                  tokenProvider: MatchPullTokenProvider(),
                                  transport: transport)
    let repository = BackendJournalRepository(authStateProvider: auth, api: BackendJournalRepositoryAPI(client: client))
    try await waitForJournalEntry(id, matchId: matchId, repository: repository)
    let cachedEntry = try await repository.loadLatest(for: matchId)
    let opened = try XCTUnwrap(cachedEntry)
    XCTAssertTrue(transport.cursors.allSatisfy { $0 != nil })

    transport.rows = [tombstone]
    try await waitForJournalEntry(nil, matchId: matchId, repository: repository)
    let unrelatedID = UUID()
    let unrelatedMatch = UUID()
    let unrelated = active.merging([
      "id": unrelatedID.uuidString, "match_id": unrelatedMatch.uuidString,
      "updated_at": "2026-12-29T03:58:22.123Z",
    ]) { _, new in new }
    transport.rows = [active, unrelated]
    // Applying the other entry proves this response, including the stale copy, was consumed.
    try await waitForJournalEntry(unrelatedID, matchId: unrelatedMatch, repository: repository)
    let replayed = try await repository.loadLatest(for: matchId)
    XCTAssertNil(replayed)

    transport.postConflicts = true
    do {
      try await repository.upsert(opened)
      XCTFail("A stale assessment edit must fail")
    } catch BackendAPIError.validation(message: let message, details: _) {
      XCTAssertTrue(message?.contains("changed on another device") == true)
    }
    XCTAssertEqual(transport.postedBase, activeDate)
    transport.postConflicts = false

    // A lost DELETE acknowledgement returns not_found on retry. The known
    // assessment ID remains available for an explicit re-add.
    try await repository.delete(id: id)
    transport.rows = [tombstone]
    transport.postRow = active.merging(["updated_at": "2026-12-29T03:58:22.123Z"]) { _, new in new }
    let replacement = try await repository.create(
      matchId: matchId, rating: 3, overall: "Synthetic replacement", wentWell: nil, toImprove: nil)
    XCTAssertEqual(replacement.id, id)
    XCTAssertEqual(transport.postedID, id)
    XCTAssertEqual(transport.postedBase, deletedDate)
    XCTAssertEqual(transport.deleteCount, 1)
  }

  func testInclusiveBoundaryPolicyOnlyAppliesStrictlyNewerRows() {
    XCTAssertTrue(BackendQuery.shouldApplyCollectionRow(
      updatedAt: remoteChangeAt,
      over: nil))
    XCTAssertFalse(BackendQuery.shouldApplyCollectionRow(
      updatedAt: remoteChangeAt,
      over: remoteChangeAt))
    XCTAssertFalse(BackendQuery.shouldApplyCollectionRow(
      updatedAt: cachedAt,
      over: remoteChangeAt))
    XCTAssertTrue(BackendQuery.shouldApplyCollectionRow(
      updatedAt: pushReceiptAt,
      over: remoteChangeAt))
  }
}

extension BackendCollectionCursorTests {
  private func makeContainer(_ schema: Schema) throws -> ModelContainer {
    let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    return try ModelContainer(for: schema, configurations: [configuration])
  }

  private func waitForJournalEntry(
    _ id: UUID?,
    matchId: UUID,
    repository: BackendJournalRepository
  ) async throws {
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
      if try await repository.loadLatest(for: matchId)?.id == id { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for journal synchronization")
    throw URLError(.timedOut)
  }

  private func completedMatch(home: String, away: String) -> CompletedMatch {
    CompletedMatch(
      completedAt: cachedAt,
      match: Match(homeTeam: home, awayTeam: away),
      events: [],
      ownerId: ownerId.uuidString)
  }

  private func remoteSchedule(
    id: UUID,
    home: String,
    away: String,
    updatedAt: Date,
    deletedAt: Date? = nil) -> ScheduleRemoteContract.RemoteScheduledMatch
  {
    ScheduleRemoteContract.RemoteScheduledMatch(
      id: id,
      ownerId: ownerId,
      homeTeamName: home,
      awayTeamName: away,
      kickoffAt: cachedAt,
      status: .scheduled,
      competitionId: nil,
      competitionName: nil,
      venueId: nil,
      venueName: nil,
      homeTeamId: nil,
      awayTeamId: nil,
      homeMatchSheet: nil,
      awayMatchSheet: nil,
      notes: nil,
      sourceDeviceId: nil,
      createdAt: cachedAt,
      updatedAt: updatedAt,
      deletedAt: deletedAt)
  }

  private func waitUntil(
    timeout: TimeInterval = 3,
    condition: @escaping @MainActor () -> Bool) async throws
  {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("Timed out waiting for repository synchronization")
    throw URLError(.timedOut)
  }
}

@MainActor
private final class CollectionCursorAuthStub: @MainActor AuthStateProviding {
  private var ownerId: UUID?
  private let stateSubject = PassthroughSubject<AuthState, Never>()

  init(ownerId: UUID) {
    self.ownerId = ownerId
  }

  var state: AuthState {
    guard let ownerId else { return .signedOut }
    return .signedIn(userId: ownerId.uuidString, email: nil, displayName: nil)
  }

  func setOwner(_ ownerId: UUID?) {
    self.ownerId = ownerId
    stateSubject.send(state)
  }

  var currentUserId: String? { ownerId?.uuidString }
  var currentEmail: String? { nil }
  var currentDisplayName: String? { nil }
  var statePublisher: AnyPublisher<AuthState, Never> { stateSubject.eraseToAnyPublisher() }
}

@MainActor
private final class TeamCursorRemoteSpy: TeamRemoteServing {
  let pushReceiptAt: Date
  let tombstone: TeamRemoteContract.RemoteTeam
  var fetchCursors: [Date?] = []
  var pushCount = 0

  init(pushReceiptAt: Date, tombstone: TeamRemoteContract.RemoteTeam) {
    self.pushReceiptAt = pushReceiptAt
    self.tombstone = tombstone
  }

  func fetchTeams(
    ownerId _: UUID,
    updatedAfter: Date?) async throws -> [TeamRemoteContract.RemoteTeam]
  {
    while pushCount == 0 { await Task.yield() }
    fetchCursors.append(updatedAfter)
    return shouldReturnTombstone(updatedAfter, tombstoneAt: tombstone.team.updatedAt)
      ? [tombstone]
      : []
  }

  func syncTeamBundle(
    _: TeamRemoteContract.TeamBundleRequest) async throws -> TeamRemoteContract.SyncResult
  {
    pushCount += 1
    return .init(updatedAt: pushReceiptAt)
  }

  func deleteTeam(teamId _: UUID) async throws {}
}

@MainActor
private final class ScheduleCursorRemoteSpy: ScheduleRemoteServing {
  let pushReceiptAt: Date
  let tombstone: ScheduleRemoteContract.RemoteScheduledMatch
  var fetchCursors: [Date?] = []
  var pushCount = 0

  init(pushReceiptAt: Date, tombstone: ScheduleRemoteContract.RemoteScheduledMatch) {
    self.pushReceiptAt = pushReceiptAt
    self.tombstone = tombstone
  }

  func fetchScheduledMatches(
    ownerId _: UUID,
    updatedAfter: Date?) async throws -> [ScheduleRemoteContract.RemoteScheduledMatch]
  {
    while pushCount == 0 { await Task.yield() }
    fetchCursors.append(updatedAfter)
    return shouldReturnTombstone(updatedAfter, tombstoneAt: tombstone.updatedAt)
      ? [tombstone]
      : []
  }

  func syncScheduledMatch(
    _: ScheduleRemoteContract.UpsertRequest) async throws -> ScheduleRemoteContract.SyncResult
  {
    pushCount += 1
    return .init(updatedAt: pushReceiptAt)
  }

  func deleteScheduledMatch(id _: UUID) async throws {}
}

@MainActor
private final class ScheduleReplayRemoteSpy: ScheduleRemoteServing {
  let highWatermark: ScheduleRemoteContract.RemoteScheduledMatch
  let lateCommit: ScheduleRemoteContract.RemoteScheduledMatch
  var replayRows: [ScheduleRemoteContract.RemoteScheduledMatch] = []
  var fetchCursors: [Date?] = []

  init(
    highWatermark: ScheduleRemoteContract.RemoteScheduledMatch,
    lateCommit: ScheduleRemoteContract.RemoteScheduledMatch)
  {
    self.highWatermark = highWatermark
    self.lateCommit = lateCommit
  }

  func fetchScheduledMatches(
    ownerId _: UUID,
    updatedAfter: Date?) async throws -> [ScheduleRemoteContract.RemoteScheduledMatch]
  {
    fetchCursors.append(updatedAfter)
    switch fetchCursors.count {
    case 1:
      return [highWatermark]
    case 2:
      guard let updatedAfter, updatedAfter <= lateCommit.updatedAt else { return [] }
      return [lateCommit]
    default:
      return replayRows.filter { row in
        guard let updatedAfter else { return false }
        return row.updatedAt >= updatedAfter
      }
    }
  }

  func syncScheduledMatch(
    _: ScheduleRemoteContract.UpsertRequest) async throws -> ScheduleRemoteContract.SyncResult
  {
    throw ScheduleRemoteContract.APIError.invalidResponse
  }

  func deleteScheduledMatch(id _: UUID) async throws {}
}

@MainActor
private final class MatchCursorRemoteSpy: MatchRemoteServing {
  let pushReceiptAt: Date
  let tombstone: MatchRemoteContract.RemoteMatchBundle
  var fetchCursors: [Date?] = []
  var pushCount = 0

  init(pushReceiptAt: Date, tombstone: MatchRemoteContract.RemoteMatchBundle) {
    self.pushReceiptAt = pushReceiptAt
    self.tombstone = tombstone
  }

  func ingestMatchBundle(
    _ upload: MatchRemoteContract.PendingUpload) async throws -> MatchRemoteContract.SyncResult
  {
    pushCount += 1
    return .init(matchId: upload.request.match.id, updatedAt: pushReceiptAt)
  }

  func fetchMatchBundles(
    ownerId _: UUID,
    updatedAfter: Date?) async throws -> [MatchRemoteContract.RemoteMatchBundle]
  {
    while pushCount == 0 { await Task.yield() }
    fetchCursors.append(updatedAfter)
    return shouldReturnTombstone(updatedAfter, tombstoneAt: tombstone.match.updatedAt)
      ? [tombstone]
      : []
  }

  func deleteMatch(id _: UUID) async throws {}
}

@MainActor
private final class LostReceiptRemote: MatchRemoteServing {
  var ready = false
  var uploads: [MatchRemoteContract.PendingUpload] = []

  func ingestMatchBundle(_ upload: MatchRemoteContract.PendingUpload) async throws -> MatchRemoteContract.SyncResult {
    uploads.append(upload)
    if uploads.count == 1 { throw URLError(.networkConnectionLost) }
    return .init(matchId: upload.request.match.id, updatedAt: Date(timeIntervalSince1970: 1_798_516_700.123))
  }

  func fetchMatchBundles(ownerId _: UUID, updatedAfter _: Date?) async throws
    -> [MatchRemoteContract.RemoteMatchBundle]
  {
    ready = true
    return []
  }

  func deleteMatch(id _: UUID) async throws {}
}

@MainActor
private final class MatchQueueRemoteSpy: MatchRemoteServing {
  var waitingForSchedule = false
  var loseFirstAcknowledgement = false
  var loseFirstDeleteAcknowledgement = false
  var rejectAsDeleted = false
  var rejectVersionConflict = false
  var uploads: [MatchRemoteContract.PendingUpload] = []
  var deletedIDs: [UUID] = []
  var remoteBundles: [MatchRemoteContract.RemoteMatchBundle] = []
  var fetchCursors: [Date?] = []
  var uploadReceipts: AsyncStream<Date>?

  func ingestMatchBundle(_ upload: MatchRemoteContract.PendingUpload) async throws -> MatchRemoteContract.SyncResult {
    uploads.append(upload)
    if rejectAsDeleted { throw BackendAPIError.validation(message: "match_deleted", details: nil) }
    if rejectVersionConflict { throw BackendAPIError.validation(message: "match_version_conflict", details: nil) }
    if loseFirstAcknowledgement && uploads.count == 1 { throw URLError(.networkConnectionLost) }
    if waitingForSchedule && upload.request.match.scheduledMatchId != nil {
      throw BackendAPIError.forbidden(message: "forbidden_reference")
    }
    if let uploadReceipts {
      for await date in uploadReceipts {
        return .init(matchId: upload.request.match.id, updatedAt: date)
      }
      throw CancellationError()
    }
    return .init(matchId: upload.request.match.id, updatedAt: Date())
  }

  func fetchMatchBundles(ownerId _: UUID, updatedAfter: Date?) async throws
    -> [MatchRemoteContract.RemoteMatchBundle]
  {
    self.fetchCursors.append(updatedAfter)
    return self.remoteBundles.filter { $0.match.updatedAt >= (updatedAfter ?? .distantPast) }
  }

  func deleteMatch(id: UUID) async throws {
    deletedIDs.append(id)
    if loseFirstDeleteAcknowledgement && deletedIDs.count == 1 { throw URLError(.networkConnectionLost) }
  }
}

@MainActor
private struct MatchPullTokenProvider: SessionTokenProviding {
  func sessionToken() async throws -> String { "synthetic-test-session" }
}

@MainActor
private struct MatchPullHTTPTransport: BackendHTTPTransport {
  let body: Data

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let response = HTTPURLResponse(
      url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)
    return (body, try XCTUnwrap(response))
  }

  func stream(for _: URLRequest) async throws -> BackendHTTPStream {
    throw BackendAPIError.invalidRequest
  }
}

@MainActor
private final class JournalCursorHTTPTransport: BackendHTTPTransport {
  var rows: [[String: String]]
  var cursors: [String?] = []
  var postedID: UUID?
  var postedBase: String?
  var deleteCount = 0
  var postConflicts = false
  var postRow: [String: String]?

  init(rows: [[String: String]]) { self.rows = rows }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let url = try XCTUnwrap(request.url)
    let status: Int
    let body: Any
    switch request.httpMethod {
    case "DELETE":
      deleteCount += 1
      status = 404
      body = ["error": "not_found"]
    case "POST":
      let data = try XCTUnwrap(request.httpBody)
      let requestBody = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      postedID = (requestBody["id"] as? String).flatMap(UUID.init(uuidString:))
      postedBase = requestBody["base_updated_at"] as? String
      if postConflicts {
        status = 409
        body = ["error": "assessment_conflict"]
      } else {
        status = 200
        let saved = try XCTUnwrap(postRow)
        rows.removeAll { $0["id"] == saved["id"] }
        rows.append(saved)
        body = saved
      }
    default:
      cursors.append(URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == "updatedAfter" }?.value)
      status = 200
      body = rows
    }
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    return (try JSONSerialization.data(withJSONObject: body), try XCTUnwrap(response))
  }

  func stream(for _: URLRequest) async throws -> BackendHTTPStream {
    throw BackendAPIError.invalidRequest
  }
}

private final class EmptyMatchBacklog: MatchSyncBacklogStoring {
  func loadPendingPushMetadata() -> [UUID: MatchSyncPushMetadata] { [:] }
  func updatePendingPushMetadata(_: MatchSyncPushMetadata, for _: UUID) {}
  func removePendingPushMetadata(for _: UUID) {}
}

private func shouldReturnTombstone(_ cursor: Date?, tombstoneAt: Date) -> Bool {
  guard let cursor else { return false }
  return cursor <= tombstoneAt
}
