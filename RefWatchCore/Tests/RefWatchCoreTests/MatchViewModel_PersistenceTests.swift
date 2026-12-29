import XCTest
@testable import RefWatchCore

@MainActor
private final class MockMatchHistoryService: MatchHistoryStoring {
    var saved: [CompletedMatch] = []
    func loadAll() throws -> [CompletedMatch] { saved }
    var shouldFail = false
    var attempts: [CompletedMatch] = []

    func save(_ match: CompletedMatch) throws {
        attempts.append(match)
        guard !shouldFail else { throw CocoaError(.fileWriteOutOfSpace) }
        saved.append(match)
    }
    func delete(id: UUID) throws { saved.removeAll { $0.id == id } }
    func wipeAll() throws { saved.removeAll() }
}

@MainActor
final class MatchViewModel_PersistenceTests: XCTestCase {

    func test_finalizeMatch_persists_snapshot_and_clears_state() async throws {
        let mock = MockMatchHistoryService()
        let lifecycleHaptics = MatchLifecycleHapticsSpy()
        let vm = MatchViewModel(history: mock, lifecycleHaptics: lifecycleHaptics)

        vm.configureMatch(duration: 90, periods: 2, halfTimeLength: 15, hasExtraTime: false, hasPenalties: false)
        vm.createMatch()
        vm.recordGoal(team: .home, goalType: .regular, playerNumber: 9)
        let cancelCountBeforeFinalize = lifecycleHaptics.cancelCount
        vm.finalizeMatch()

        XCTAssertEqual(mock.saved.count, 1)
        if let snap = mock.saved.first {
            XCTAssertEqual(snap.match.homeScore, 1)
            XCTAssertEqual(snap.match.awayScore, 0)
            XCTAssertEqual(snap.events.last?.eventType.displayName, "Match End")
        }
        XCTAssertNil(vm.currentMatch)
        XCTAssertEqual(lifecycleHaptics.cancelCount, cancelCountBeforeFinalize + 1)
    }

    func testFinalizeMatch_whenSaveFails_restoresTheSameCompletionAndOwner() async throws {
        let history = MockMatchHistoryService()
        history.shouldFail = true
        let session = FinalSaveSessionStore()
        let lifecycleHaptics = MatchLifecycleHapticsSpy()
        let owner = UUID()
        let handoff = TestMatchHandoff(ownerID: owner)
        let vm = MatchViewModel(
            history: history,
            lifecycleHaptics: lifecycleHaptics,
            connectivity: handoff,
            activeMatchSessionStore: session)

        vm.configureMatch(duration: 90, periods: 2, halfTimeLength: 15, hasExtraTime: false, hasPenalties: false)
        vm.createMatch()
        vm.startMatch()
        vm.recordGoal(team: .home, goalType: .regular, playerNumber: 7)
        vm.abandonMatch()
        vm.abandonMatch()
        let cancelCountBeforeFinalize = lifecycleHaptics.cancelCount
        XCTAssertFalse(vm.finalizeMatch())

        XCTAssertNotNil(vm.lastPersistenceError)
        XCTAssertNotNil(vm.currentMatch)
        XCTAssertFalse(vm.matchCompleted)
        XCTAssertTrue(vm.isFullTime)
        XCTAssertTrue(vm.isFinalSavePending)
        XCTAssertTrue(handoff.deliveries.isEmpty)
        let first = try XCTUnwrap(history.attempts.first)
        XCTAssertEqual(session.snapshot?.pendingCompletion?.id, first.id)
        XCTAssertEqual(first.ownerId, owner.uuidString)
        XCTAssertEqual(first.events.filter { $0.eventType == .matchEnd }.count, 1)
        XCTAssertEqual(lifecycleHaptics.cancelCount, cancelCountBeforeFinalize + 1)

        handoff.completedMatchOwnerID = UUID()
        history.shouldFail = false
        let relaunched = MatchViewModel(history: history, connectivity: handoff, activeMatchSessionStore: session)
        XCTAssertTrue(relaunched.restorePersistedActiveMatchSessionIfAvailable())
        XCTAssertTrue(relaunched.isFullTime)
        XCTAssertTrue(relaunched.isFinalSavePending)

        // Stale phone controls or watch actions cannot change a frozen result.
        relaunched.startMatch()
        relaunched.resumeMatch()
        relaunched.startNextPeriod()
        relaunched.endHalfTimeManually()
        XCTAssertFalse(relaunched.waitingForSecondHalfStart)
        relaunched.recordGoal(team: .away, goalType: .regular, playerNumber: 9)
        relaunched.addCard(isHome: true, isYellow: true)
        relaunched.addSubstitution(isHome: false)
        XCTAssertNil(relaunched.recordEvent(.matchEnd, details: .general))
        XCTAssertFalse(relaunched.undoLastUserEvent())
        XCTAssertFalse(relaunched.isMatchInProgress)
        XCTAssertTrue(relaunched.isFullTime)
        XCTAssertEqual(relaunched.currentMatch?.awayScore, 0)
        XCTAssertEqual(relaunched.currentMatch?.homeYellowCards, 0)
        XCTAssertEqual(relaunched.currentMatch?.awaySubs, 0)
        XCTAssertEqual(relaunched.matchEvents.map(\.id), first.events.map(\.id))
        XCTAssertEqual(session.snapshot?.pendingCompletion?.id, first.id)

        XCTAssertTrue(relaunched.finalizeMatch())
        XCTAssertNil(relaunched.currentMatch)
        XCTAssertTrue(relaunched.matchCompleted)
        XCTAssertNil(session.snapshot)

        let saved = try XCTUnwrap(history.saved.first)
        XCTAssertEqual(saved.id, first.id)
        XCTAssertEqual(saved.completedAt, first.completedAt)
        XCTAssertEqual(saved.ownerId, owner.uuidString)
        XCTAssertEqual(saved.match.homeScore, 1)
        XCTAssertEqual(saved.events.map(\.id), first.events.map(\.id))
        XCTAssertEqual(handoff.deliveries.map(\.id), [saved.id])
    }

    func testFinalizeMatch_whenHandoffFailsAfterHistorySave_retryDoesNotDuplicateHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = MatchHistoryService(baseDirectory: directory)
        let session = FinalSaveSessionStore()
        let handoff = TestMatchHandoff(ownerID: UUID())
        handoff.shouldFail = true
        let vm = MatchViewModel(history: history, connectivity: handoff, activeMatchSessionStore: session)
        vm.createMatch()
        vm.startMatch()
        XCTAssertFalse(vm.finalizeMatch())
        let matchID = try XCTUnwrap(history.loadAll().first?.id)
        XCTAssertEqual(session.snapshot?.pendingCompletion?.id, matchID)
        vm.resetMatch()
        XCTAssertTrue(vm.isFinalSavePending)

        handoff.shouldFail = false
        let relaunched = MatchViewModel(history: history, connectivity: handoff, activeMatchSessionStore: session)
        XCTAssertTrue(relaunched.restorePersistedActiveMatchSessionIfAvailable())
        XCTAssertTrue(relaunched.finalizeMatch())
        XCTAssertEqual(try history.loadAll().map(\.id), [matchID])
        XCTAssertEqual(handoff.deliveries.map(\.id), [matchID])
    }

    func testFinalizeMatch_whenUnboundAtKickoff_staysUnboundAfterLaterSignIn() async throws {
        let history = MockMatchHistoryService()
        let handoff = TestMatchHandoff(ownerID: nil)
        let vm = MatchViewModel(history: history, connectivity: handoff)
        vm.createMatch()
        vm.startMatch()
        handoff.completedMatchOwnerID = UUID()
        XCTAssertTrue(vm.finalizeMatch())
        XCTAssertNil(try XCTUnwrap(history.saved.first).ownerId)
        XCTAssertNil(try XCTUnwrap(handoff.deliveries.first).ownerId)
    }

    func testSelectMatch_whenAStaleScheduleIsTappedAfterAccountSwitch_rejectsTheSelection() async throws {
        let ownerA = UUID()
        let ownerB = UUID()
        let handoff = TestMatchHandoff(ownerID: ownerA)
        let vm = MatchViewModel(history: MockMatchHistoryService(), connectivity: handoff)
        let first = MatchLibrarySchedule(
            id: UUID(), homeName: "Home", awayName: "Away", kickoff: Date(), statusRaw: "scheduled")
        vm.updateLibrary(with: MatchLibrarySnapshot(schedules: [first]), ownerID: ownerA)
        let staleSelection = try XCTUnwrap(vm.savedMatches.first)

        handoff.completedMatchOwnerID = ownerB
        XCTAssertFalse(vm.selectMatch(staleSelection))
        XCTAssertNil(vm.currentMatch)
        vm.updateLibrary(with: MatchLibrarySnapshot(), ownerID: ownerB)
        XCTAssertFalse(vm.selectMatch(staleSelection))
    }

    func testReset_afterAccountChange_keepsTheOriginalFixtureOwnerThroughRestart() throws {
        let owner = UUID()
        let handoff = TestMatchHandoff(ownerID: owner)
        let store = FinalSaveSessionStore()
        let history = MockMatchHistoryService()
        let vm = MatchViewModel(history: history, connectivity: handoff, activeMatchSessionStore: store)
        let fixture = MatchLibrarySchedule(
            id: UUID(), homeName: "Home", awayName: "Away", kickoff: Date(), statusRaw: "scheduled")
        vm.updateLibrary(with: MatchLibrarySnapshot(schedules: [fixture]), ownerID: owner)
        XCTAssertTrue(vm.selectMatch(try XCTUnwrap(vm.savedMatches.first)))
        vm.startMatch()
        vm.recordGoal(team: .home, goalType: .regular)
        let newOwner = UUID()
        handoff.completedMatchOwnerID = newOwner
        vm.updateLibrary(with: MatchLibrarySnapshot(), ownerID: newOwner)
        vm.resetMatch()
        vm.startMatch()
        XCTAssertEqual(store.snapshot?.completedMatchOwnerID, owner)
        XCTAssertEqual(store.snapshot?.match.scheduledMatchId, fixture.id)
        XCTAssertEqual(store.snapshot?.match.homeScore, 0)
        XCTAssertTrue(vm.finalizeMatch())
        XCTAssertEqual(history.saved.first?.ownerId, owner.uuidString)
        XCTAssertEqual(handoff.deliveries.first?.ownerId, owner.uuidString)
        vm.createMatch()
        XCTAssertEqual(store.snapshot?.completedMatchOwnerID, newOwner)
        vm.navigateHome()
    }

    func testDiscard_whenTheCheckpointCannotBeRemoved_keepsPlayingUntilRetry() throws {
        let owner = UUID()
        let handoff = TestMatchHandoff(ownerID: owner)
        let store = FinalSaveSessionStore()
        let vm = MatchViewModel(
            history: MockMatchHistoryService(), connectivity: handoff, activeMatchSessionStore: store)
        vm.createMatch()
        vm.startMatch()
        vm.recordGoal(team: .home, goalType: .regular)
        let matchID = try XCTUnwrap(vm.currentMatch?.id)
        let eventIDs = vm.matchEvents.map(\.id)
        store.refuseClear = true
        XCTAssertFalse(vm.navigateHome())
        XCTAssertFalse(vm.resetMatch())
        XCTAssertFalse(vm.createMatch())
        XCTAssertEqual(vm.currentMatch?.id, matchID)
        XCTAssertEqual(vm.savedMatches.map(\.id), [matchID])
        XCTAssertEqual(vm.currentMatch?.homeScore, 1)
        XCTAssertEqual(vm.matchEvents.map(\.id), eventIDs)
        XCTAssertTrue(vm.isMatchInProgress)
        XCTAssertEqual(store.snapshot?.completedMatchOwnerID, owner)
        XCTAssertEqual(store.snapshot?.matchEvents.map(\.id), eventIDs)
        vm.recordGoal(team: .away, goalType: .regular)
        XCTAssertEqual(store.snapshot?.match.awayScore, 1)
        store.refuseClear = false
        XCTAssertTrue(vm.navigateHome())
        XCTAssertNil(vm.currentMatch)
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(vm.savedMatches.isEmpty)
        XCTAssertTrue(handoff.deliveries.isEmpty)
    }

    func testDiscardAfterKickoff_doesNotReopenTheMatchOnForegroundOrKeepALocalDraft() throws {
        let handoff = TestMatchHandoff(ownerID: UUID())
        let store = FinalSaveSessionStore()
        let history = MockMatchHistoryService()
        let vm = MatchViewModel(history: history, connectivity: handoff, activeMatchSessionStore: store)
        vm.createMatch()
        vm.startMatch()
        XCTAssertEqual(vm.savedMatches.count, 1)
        vm.navigateHome()
        vm.reconcileBackgroundRuntimeSession()
        XCTAssertNil(vm.currentMatch)
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(vm.savedMatches.isEmpty)
        XCTAssertTrue(history.saved.isEmpty)
        XCTAssertTrue(handoff.deliveries.isEmpty)
    }

    func testRestore_whenAnotherAccountIsSignedIn_keepsOriginalDraftAndExcludesTheNewRoster() async throws {
        let ownerA = UUID()
        let ownerB = UUID()
        let handoff = TestMatchHandoff(ownerID: ownerA)
        let store = FinalSaveSessionStore()
        let original = MatchViewModel(
            history: MockMatchHistoryService(), connectivity: handoff, activeMatchSessionStore: store)
        let teamA = MatchLibraryTeam(id: UUID(), name: "United")
        original.updateLibrary(with: MatchLibrarySnapshot(teams: [teamA]), ownerID: ownerA)
        original.createMatch()
        original.startMatch()
        let priorMatch = try XCTUnwrap(original.currentMatch)
        XCTAssertEqual(original.participantLibraryTeams.map(\.id), [teamA.id])

        handoff.completedMatchOwnerID = ownerB
        let restored = MatchViewModel(
            history: MockMatchHistoryService(), connectivity: handoff, activeMatchSessionStore: store)
        XCTAssertTrue(restored.restorePersistedActiveMatchSessionIfAvailable())
        let teamB = MatchLibraryTeam(id: UUID(), name: "United")
        restored.updateLibrary(with: MatchLibrarySnapshot(teams: [teamB]), ownerID: ownerB)
        XCTAssertEqual(restored.currentMatch?.id, priorMatch.id)
        XCTAssertTrue(restored.participantLibraryTeams.isEmpty)
        XCTAssertTrue(restored.savedMatches.isEmpty)
        restored.resetMatch()
        XCTAssertFalse(restored.selectMatch(priorMatch))

        handoff.completedMatchOwnerID = ownerA
        restored.updateLibrary(with: MatchLibrarySnapshot(teams: [teamA]), ownerID: ownerA)
        XCTAssertTrue(restored.selectMatch(priorMatch))
        XCTAssertEqual(restored.participantLibraryTeams.map(\.id), [teamA.id])
    }

    func testDeleteCompletedMatch_whenTheWatchOwnerChanged_rejectsAStaleHistoryAction() async throws {
        let owner = UUID()
        let handoff = TestMatchHandoff(ownerID: owner)
        let history = MockMatchHistoryService()
        let result = CompletedMatch(match: Match(), events: [], ownerId: owner.uuidString)
        try history.save(result)
        let vm = MatchViewModel(history: history, connectivity: handoff)
        XCTAssertEqual(vm.loadCompletedMatches().map(\.id), [result.id])

        handoff.completedMatchOwnerID = UUID()
        vm.deleteCompletedMatch(id: result.id)
        XCTAssertTrue(vm.loadCompletedMatches().isEmpty)
        XCTAssertEqual(history.saved.map(\.id), [result.id])
    }
}

@MainActor
private final class FinalSaveSessionStore: ActiveMatchSessionStoring {
    var snapshot: ActiveMatchSessionSnapshot?
    var refuseClear = false

    func load() throws -> ActiveMatchSessionSnapshot? { snapshot }
    func save(_ snapshot: ActiveMatchSessionSnapshot) throws { self.snapshot = snapshot }
    func clear() throws {
        if refuseClear { throw CocoaError(.fileWriteNoPermission) }
        snapshot = nil
    }
}

@MainActor
private final class TestMatchHandoff: ConnectivitySyncProviding {
    var completedMatchOwnerID: UUID?
    var shouldFail = false
    var deliveries: [CompletedMatch] = []

    init(ownerID: UUID?) {
        self.completedMatchOwnerID = ownerID
    }

    func sendCompletedMatch(_ match: CompletedMatch) throws {
        guard !shouldFail else { throw CocoaError(.fileWriteOutOfSpace) }
        deliveries.append(match)
    }
}

private final class MatchLifecycleHapticsSpy: MatchLifecycleHapticsProviding {
    private(set) var cancelCount: Int = 0

    func play(_ cue: MatchLifecycleHapticCue) {}

    func cancelPendingPlayback() {
        self.cancelCount += 1
    }
}
