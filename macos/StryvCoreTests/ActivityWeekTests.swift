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
