import Foundation
import Testing
@testable import StryvCore

struct ActivityWeekTests {
    private let work = ActivityCategory(id: "work", name: "Work", colorHex: "#95B99B")
    private let rest = ActivityCategory(id: ActivityDefaults.breakID, name: "Break", colorHex: "#8E9A9D")

    @Test func splitsMidnightAndKeepsOneVisitAcrossDaylightSavingTime() throws {
        let calendar = try calendar(in: "America/Los_Angeles")
        let saturday = try date(2026, 3, 7, hour: 23, calendar: calendar)
        let sunday = try date(2026, 3, 8, hour: 4, calendar: calendar)
        let interval = try #require(calendar.dateInterval(of: .weekOfYear, for: saturday))
        let session = visit("overnight", from: saturday, to: sunday)

        let week = ActivityWeek(interval: interval, sessions: [session], asOf: interval.end, calendar: calendar)

        #expect(interval.duration == 167 * 3_600)
        #expect(week.days.count == 7)
        #expect(week.days.map { calendar.component(.weekday, from: $0.date) } == [2, 3, 4, 5, 6, 7, 1])
        #expect(week.days.map(\.activeSeconds) == [0, 0, 0, 0, 0, 3_600, 3 * 3_600])
        #expect(week.activeSeconds == 4 * 3_600)
        #expect(week.averageDailySeconds == week.activeSeconds / 7)
        #expect(week.usage.combined.first?.sessions.map(\.id) == ["overnight"])
    }

    @Test func currentWeekAverageUsesElapsedDaysAndOmitsBreaksAndFutureTime() throws {
        let calendar = try calendar(in: "UTC")
        let monday = try date(2026, 3, 2, calendar: calendar)
        let wednesday = try date(2026, 3, 4, hour: 10, calendar: calendar)
        let interval = try #require(calendar.dateInterval(of: .weekOfYear, for: wednesday))
        let web = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "www.youtube.com")
        let sessions = [
            visit("crosses-start", from: monday.addingTimeInterval(-1_800), to: monday.addingTimeInterval(1_800)),
            visit("idle", from: monday.addingTimeInterval(1_800), to: monday.addingTimeInterval(3_600), app: .idle),
            visit("crosses-now", from: wednesday.addingTimeInterval(-3_600), to: wednesday.addingTimeInterval(3_600), app: web),
            visit("future", from: wednesday.addingTimeInterval(86_400), to: wednesday.addingTimeInterval(90_000), app: web),
        ]

        let week = ActivityWeek(interval: interval, sessions: sessions, asOf: wednesday, calendar: calendar)

        #expect(week.days.map(\.activeSeconds) == [1_800, 0, 3_600, 0, 0, 0, 0])
        #expect(week.activeSeconds == 5_400)
        #expect(week.averageDailySeconds == 1_800)
        #expect(week.usage.combined.map(\.name) == ["youtube.com", "Xcode"])
        #expect(week.usage.combined.map(\.seconds) == [3_600, 1_800])
    }

    @Test func chartGroupsUseDailySharesAndPreserveEveryCategorySecond() throws {
        let calendar = try calendar(in: "UTC")
        let start = try date(2026, 3, 2, calendar: calendar)
        let interval = try #require(calendar.dateInterval(of: .weekOfYear, for: start))
        let parts: [(String, TimeInterval)] = [("work", 80), ("learning", 6), ("creative", 5), ("browsing", 4), ("music", 3), ("personal", 2)]
        var offset: TimeInterval = 0
        let sessions = parts.map { id, seconds in
            defer { offset += seconds }
            return ActivitySession(
                id: id, startedAt: start.addingTimeInterval(offset), endedAt: start.addingTimeInterval(offset + seconds),
                activity: .init(appName: id, bundleIdentifier: id),
                category: .init(id: id, name: id, colorHex: "#95B99B")
            )
        }
        let week = ActivityWeek(interval: interval, sessions: sessions, asOf: interval.end, calendar: calendar)
        let day = try #require(week.days.first)

        let groups = day.chartGroups(minimumShare: 0.05)
        #expect(groups.map(\.representative.id) == ["work", "learning", "creative", "browsing"])
        #expect(groups.map(\.seconds) == [80, 6, 5, 9])
        #expect(groups.last?.totals.map(\.id) == ["browsing", "music", "personal"])
        #expect(groups.last?.isGrouped == true)
        #expect(groups.flatMap(\.totals).map(\.seconds) == day.totals.map(\.seconds))

        let compact = day.chartGroups(minimumShare: 0.25)
        #expect(compact.map(\.seconds) == [100])
        #expect(compact.first?.representative.id == "work")
        #expect(week.days.dropFirst().allSatisfy { $0.chartGroups(minimumShare: 0.05).isEmpty })
        #expect(day.chartGroups(minimumShare: 0.03).contains { $0.representative.id == "browsing" && !$0.isGrouped })
    }

    private func calendar(in timeZone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: timeZone))
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, calendar: Calendar) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    private func visit(
        _ id: String, from start: Date, to end: Date,
        app: ActivityIdentity = .init(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode")
    ) -> ActivitySession {
        ActivitySession(id: id, startedAt: start, endedAt: end, activity: app, category: app.isBreak ? rest : work)
    }
}
