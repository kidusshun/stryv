import Foundation
import StryvCore

/// A block on the timeline: a same-category run, or a cluster of short runs when activity
/// switched often. See `ActivityTimeline`.
typealias TimelineBlock = ActivityTimelineBlock

/// One device's column on the timeline. Each lane groups its own blocks, so the Mac and the
/// phone never merge into one block when used at the same time.
struct TimelineLane: Identifiable {
    let device: ActivityDeviceKind
    let blocks: [TimelineBlock]

    var id: ActivityDeviceKind { device }

    var title: String {
        switch device {
        case .mac: "Mac"
        case .phone: "iPhone"
        }
    }
}

/// Derived, display-only views of one day's data.
struct DayLayout {
    let dayStart: Date
    let dayEnd: Date
    /// The Mac first, then the phone. Only devices with activity that day.
    let lanes: [TimelineLane]
    /// Every lane's blocks.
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
        lanes = [ActivityDeviceKind.mac, .phone].compactMap { device in
            let laneSessions = sessions.filter { $0.device == device && !$0.isBreak }
            guard !laneSessions.isEmpty else { return nil }
            return TimelineLane(device: device, blocks: ActivityTimeline.blocks(
                for: laneSessions, dayStart: start, dayEnd: end, ongoingSessionID: day.ongoingSessionID
            ))
        }
        blocks = lanes.flatMap(\.blocks)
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
        guard let first = blocks.map(\.start).min() else { return nil }
        return max(0, Calendar.current.component(.hour, from: first) - 1)
    }
}
