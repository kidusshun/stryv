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
    let trackedSeconds: TimeInterval
    /// Active usage by category, app, and site.
    let usage: ActivityUsageDay
    var activeTotals: [ActivityCategoryTotal] { usage.activeTotals }
    let activeSeconds: TimeInterval
    /// The visit still being recorded, when this is today.
    let ongoingSessionID: String?

    init(day: ActivityDay, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: day.date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        dayStart = start
        dayEnd = end
        ongoingSessionID = day.ongoingSessionID

        let sessions = day.sessions
            .filter { $0.endedAt > $0.startedAt }
            .sorted { $0.startedAt < $1.startedAt }
        blocks = ActivityTimeline.blocks(for: sessions, dayStart: start, dayEnd: end, ongoingSessionID: ongoingSessionID)
        trackedSeconds = day.totals.reduce(0) { $0 + max(0, $1.seconds) }
        usage = ActivityUsageDay(sessions: sessions)
        activeSeconds = usage.activeTotals.reduce(0) { $0 + $1.seconds }
    }

    /// An empty day, used when loading fails.
    static func empty(_ date: Date) -> DayLayout {
        DayLayout(day: ActivityDay(date: date, sessions: []))
    }

    /// Hours worth showing first: from an hour before the first activity.
    var firstActiveHour: Int? {
        guard let first = blocks.first else { return nil }
        return max(0, Calendar.current.component(.hour, from: first.start) - 1)
    }
}
