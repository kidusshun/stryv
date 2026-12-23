import Foundation

/// Screen time for a calendar week, with calendar-day buckets and one combined usage ranking.
public struct ActivityWeek: Sendable {
    public struct Day: Identifiable, Sendable {
        public struct ChartGroup: Sendable {
            /// The constituent category totals, largest first.
            public let totals: [ActivityCategoryTotal]
            public let representative: ActivityCategory
            public var seconds: TimeInterval { totals.reduce(0) { $0 + $1.seconds } }
            public var isGrouped: Bool { totals.count > 1 }
        }

        public var id: Date { date }
        public let date: Date
        public let totals: [ActivityCategoryTotal]
        public var activeSeconds: TimeInterval { totals.reduce(0) { $0 + $1.seconds } }

        /// Condenses small slices for display without changing any category totals. A small
        /// remainder that still falls below the threshold joins the smallest visible slice.
        public func chartGroups(minimumShare: Double) -> [ChartGroup] {
            let cutoff = activeSeconds * min(1, max(0, minimumShare))
            var visible: [ChartGroup] = []
            var small: [ActivityCategoryTotal] = []
            for total in totals {
                if total.seconds >= cutoff {
                    visible.append(ChartGroup(totals: [total], representative: total.category))
                } else {
                    small.append(total)
                }
            }
            guard let largestSmall = small.first else { return visible }

            let remainder = ChartGroup(totals: small, representative: largestSmall.category)
            if remainder.seconds < cutoff, let smallestVisible = visible.popLast() {
                visible.append(ChartGroup(
                    totals: smallestVisible.totals + small, representative: smallestVisible.representative
                ))
            } else {
                visible.append(remainder)
            }
            return visible
        }
    }

    public let interval: DateInterval
    public let days: [Day]
    public let usage: ActivityUsageDay
    public let activeSeconds: TimeInterval
    public let averageDailySeconds: TimeInterval

    public init(interval: DateInterval, sessions: [ActivitySession], asOf: Date, calendar: Calendar = .current) {
        self.interval = interval
        let today = calendar.startOfDay(for: asOf)
        let recordedEnd = min(interval.end, asOf)
        let active = sessions.compactMap { session -> ActivitySession? in
            guard !session.isBreak else { return nil }
            return Self.clip(session, from: interval.start, to: recordedEnd)
        }
        usage = ActivityUsageDay(sessions: active)
        activeSeconds = usage.activeTotals.reduce(0) { $0 + $1.seconds }

        let spans = (0..<7).compactMap { offset -> DateInterval? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: interval.start),
                  let day = calendar.dateInterval(of: .day, for: date),
                  day.start < interval.end else { return nil }
            return day
        }
        var totals = Array(repeating: CategoryTotals(), count: spans.count)
        for session in active {
            for (index, day) in spans.enumerated() where session.startedAt < day.end && session.endedAt > day.start {
                let time = min(session.endedAt, day.end).timeIntervalSince(max(session.startedAt, day.start))
                totals[index].add(time, to: session.category)
            }
        }
        days = zip(spans, totals).map { Day(date: $0.start, totals: $1.ranked) }
        let elapsedDays = days.prefix { $0.date <= today }.count
        averageDailySeconds = elapsedDays > 0 ? activeSeconds / Double(elapsedDays) : 0
    }

    private static func clip(_ session: ActivitySession, from start: Date, to end: Date) -> ActivitySession? {
        let start = max(session.startedAt, start)
        let end = min(session.endedAt, end)
        guard start < end else { return nil }
        if start == session.startedAt, end == session.endedAt { return session }
        return session.clipped(from: start, to: end)
    }
}
