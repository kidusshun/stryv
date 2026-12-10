import Foundation
import StryvCore

/// A block on the timeline: a same-category run, or a cluster of short runs when activity
/// switched often. See `ActivityTimeline`.
typealias TimelineBlock = ActivityTimelineBlock

/// Derived, display-only views of one day's data.
struct DayLayout {
    let dayStart: Date
    let dayEnd: Date
    let blocks: [TimelineBlock]
    let totals: [ActivityCategoryTotal]
    let trackedSeconds: TimeInterval
    /// Time per app and per website, longest first. Breaks are left out.
    let usage: ActivityUsageDay
    let longest: ActivitySession?
    let sessionCount: Int
    /// The visit still being recorded, when this is today.
    let ongoingSessionID: String?

    init(day: ActivityDay, calendar: Calendar = .current) {
        self.init(
            date: day.date, sessions: day.sessions, totals: day.totals,
            calendar: calendar, ongoingSessionID: day.ongoingSessionID
        )
    }

    /// An empty day, used when loading fails.
    static func empty(_ date: Date) -> DayLayout {
        DayLayout(date: date, sessions: [], totals: [])
    }

    init(
        date: Date, sessions rawSessions: [ActivitySession], totals rawTotals: [ActivityCategoryTotal],
        calendar: Calendar = .current, ongoingSessionID: String? = nil
    ) {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        dayStart = start
        dayEnd = end
        self.ongoingSessionID = ongoingSessionID

        let sessions = rawSessions
            .filter { $0.endedAt > $0.startedAt }
            .sorted { $0.startedAt < $1.startedAt }
        sessionCount = sessions.count

        blocks = ActivityTimeline.blocks(for: sessions, dayStart: start, dayEnd: end, ongoingSessionID: ongoingSessionID)

        totals = rawTotals.filter { $0.seconds > 0 }.sorted { $0.seconds > $1.seconds }
        trackedSeconds = totals.reduce(0) { $0 + $1.seconds }

        usage = ActivityUsageDay(sessions: sessions)

        longest = sessions.max { $0.endedAt.timeIntervalSince($0.startedAt) < $1.endedAt.timeIntervalSince($1.startedAt) }
    }

    /// Hours worth showing first: from an hour before the first activity.
    var firstActiveHour: Int? {
        guard let first = blocks.first else { return nil }
        return max(0, Calendar.current.component(.hour, from: first.start) - 1)
    }
}
