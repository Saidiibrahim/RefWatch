import Foundation
import Testing
@testable import RefWatchiOS
import RefWatchCore

@Suite("MatchesTabView Filtering")
struct MatchesTabViewFilterTests {

    @Test("Includes local midnight and early fixtures across daylight-saving boundaries")
    func includesStartOfNextDayAcrossClockChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Adelaide"))
        for (month, day) in [(4, 5), (10, 4), (12, 28)] {
            let now = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 8)))
            let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)))
            let fixtures = [-1, 0, 1_800].map {
                ScheduledMatch(homeTeam: "Home", awayTeam: "Away", kickoff: tomorrow.addingTimeInterval(Double($0)))
            }
            let groups = MatchesTabView.partitionSchedules(fixtures, now: now, calendar: calendar)
            #expect(groups.today.map(\.id) == [fixtures[0].id])
            #expect(groups.upcoming.map(\.id) == [fixtures[1].id, fixtures[2].id])
        }
    }

    @Test("Excludes completed from upcoming")
    func excludesCompletedFromUpcoming() {
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let startOfTomorrow = calendar.startOfDay(for: now).addingTimeInterval(24 * 60 * 60)
        let futureKickoff = startOfTomorrow.addingTimeInterval(3_600)

        let scheduled = ScheduledMatch(
            id: UUID(),
            homeTeam: "A",
            awayTeam: "B",
            kickoff: futureKickoff,
            status: .scheduled
        )
        let completed = ScheduledMatch(
            id: UUID(),
            homeTeam: "C",
            awayTeam: "D",
            kickoff: futureKickoff,
            status: .completed
        )

        let partitions = MatchesTabView.partitionSchedules([scheduled, completed], now: now, calendar: calendar)

        #expect(partitions.upcoming.count == 1)
        #expect(partitions.upcoming.first?.homeTeam == "A")
    }

    @Test("Retains in-progress in today")
    func retainsInProgressInToday() {
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let midday = calendar.startOfDay(for: now).addingTimeInterval(12 * 60 * 60)

        let inProgress = ScheduledMatch(
            id: UUID(),
            homeTeam: "Live A",
            awayTeam: "Live B",
            kickoff: midday,
            status: .inProgress
        )
        let completed = ScheduledMatch(
            id: UUID(),
            homeTeam: "Done A",
            awayTeam: "Done B",
            kickoff: midday,
            status: .completed
        )

        let partitions = MatchesTabView.partitionSchedules([inProgress, completed], now: now, calendar: calendar)

        #expect(partitions.today.count == 1)
        #expect(partitions.today.first?.status == .inProgress)
    }
}
