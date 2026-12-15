import Foundation

/// One block on the day timeline, with its raw sessions available for inspection.
public struct ActivityTimelineBlock: Identifiable, Sendable {
    public let id: String
    public let start: Date
    public let end: Date
    /// The underlying sessions, unclipped, in start order.
    public let sessions: [ActivitySession]
    /// Time per category inside the block (sessions clipped to the day), longest first. Never empty.
    public let composition: [ActivityCategoryTotal]
    /// Recorded time in the block (sessions clipped to the day). It is not the span: it leaves out gaps.
    public let trackedSeconds: TimeInterval

    /// The category with the most time. It colors the block.
    public var category: ActivityCategory { composition[0].category }
    /// True when the block combines short stretches from more than one category.
    public var isMixed: Bool { composition.count > 1 }
    /// Wall-clock length from the first start to the last end, gaps included. Used for geometry.
    public var span: TimeInterval { end.timeIntervalSince(start) }

    public func seconds(in categoryID: String) -> TimeInterval {
        composition.first { $0.category.id == categoryID }?.seconds ?? 0
    }

    public func contains(_ categoryID: String) -> Bool {
        seconds(in: categoryID) > 0
    }

    /// Apps in this block by time spent (clipped to the block's day), longest first.
    public var apps: [(name: String, seconds: TimeInterval)] {
        var totals: [String: TimeInterval] = [:]
        for session in sessions {
            totals[session.appName, default: 0] += clippedSeconds[session.id] ?? 0
        }
        return totals.sorted { left, right in
            left.value == right.value ? left.key < right.key : left.value > right.value
        }.map { ($0.key, $0.value) }
    }

    private let clippedSeconds: [String: TimeInterval]

    init(sessions: [ActivitySession], start: Date, end: Date, dayStart: Date, dayEnd: Date) {
        id = sessions[0].id
        self.start = start
        self.end = end
        self.sessions = sessions
        var clipped: [String: TimeInterval] = [:]
        var byCategory: [String: ActivityCategoryTotal] = [:]
        for session in sessions {
            let seconds = max(0, min(session.endedAt, dayEnd).timeIntervalSince(max(session.startedAt, dayStart)))
            clipped[session.id, default: 0] += seconds
            let previous = byCategory[session.category.id]?.seconds ?? 0
            byCategory[session.category.id] = ActivityCategoryTotal(category: session.category, seconds: previous + seconds)
        }
        clippedSeconds = clipped
        composition = ActivityCategoryTotal.sorted(Array(byCategory.values))
        trackedSeconds = composition.reduce(0) { $0 + $1.seconds }
    }
}

/// Turns a day's sessions into timeline blocks that stay readable when activity switches often.
///
/// 1. Finished sessions in the same category, no more than `splitGap` apart, join into a run.
/// 2. Runs shorter than `fragmentThreshold` that are no more than `splitGap` apart join into
///    one cluster, at most `maxClusterSpan` long.
/// 3. Finished blocks shorter than `preferredBlockSpan` join the closest finished neighbor
///    within `splitGap`, including a longer run. Ongoing and isolated blocks can stay short.
/// 4. Finished neighbors with the same main category, no more than `splitGap` apart, become one
///    block of any length, so a short detour doesn't split a long stretch.
///
/// Breaks are left out, so time away shows as a gap. Blocks never overlap in time. Every other
/// session is in exactly one block, so the blocks' `trackedSeconds` add up to the day's active time.
public enum ActivityTimeline {
    /// Time away longer than this always splits a block.
    public static let splitGap: TimeInterval = 5 * 60
    public static let fragmentThreshold: TimeInterval = 10 * 60
    public static let maxClusterSpan: TimeInterval = 60 * 60
    /// At 60 points per hour, a twenty-minute block has room for its label.
    private static let preferredBlockSpan: TimeInterval = 20 * 60

    public static func blocks(
        for sessions: [ActivitySession], dayStart: Date, dayEnd: Date, ongoingSessionID: String? = nil
    ) -> [ActivityTimelineBlock] {
        let runs = runs(for: sessions, dayStart: dayStart, dayEnd: dayEnd, ongoingSessionID: ongoingSessionID)
        var groups: [Range<Int>] = []
        for (index, run) in runs.enumerated() {
            if let last = groups.last, !run.isOngoing, !runs[last.lowerBound].isOngoing,
               run.span < fragmentThreshold, runs[last.lowerBound].span < fragmentThreshold,
               run.start.timeIntervalSince(runs[index - 1].end) <= splitGap,
               run.end.timeIntervalSince(runs[last.lowerBound].start) <= maxClusterSpan {
                groups[groups.count - 1] = last.lowerBound..<(index + 1)
            } else {
                groups.append(index..<(index + 1))
            }
        }

        func block(_ group: Range<Int>) -> ActivityTimelineBlock {
            ActivityTimelineBlock(
                sessions: runs[group].flatMap(\.sessions),
                start: runs[group.lowerBound].start, end: runs[group.upperBound - 1].end,
                dayStart: dayStart, dayEnd: dayEnd
            )
        }

        // Joining two blocks with the same main category keeps that category on top, so the
        // whole stretch can be collected before building its block.
        var stretches: [(group: Range<Int>, categoryID: String)] = []
        for group in mergeShortBlocks(groups, runs: runs) {
            let categoryID = block(group).category.id
            if let last = stretches.last, last.categoryID == categoryID,
               gap(from: last.group, to: group, in: runs) <= splitGap {
                stretches[stretches.count - 1].group = last.group.lowerBound..<group.upperBound
            } else {
                stretches.append((group, categoryID))
            }
        }
        return stretches.map { block($0.group) }
    }

    /// Time between two neighboring groups. Infinite when either is still being recorded.
    private static func gap(from left: Range<Int>, to right: Range<Int>, in runs: [Run]) -> TimeInterval {
        guard !runs[left.lowerBound].isOngoing, !runs[right.lowerBound].isOngoing else { return .infinity }
        return runs[right.lowerBound].start.timeIntervalSince(runs[left.upperBound - 1].end)
    }

    private static func mergeShortBlocks(_ groups: [Range<Int>], runs: [Run]) -> [Range<Int>] {
        var pending = groups
        var merged: [Range<Int>] = []

        func joinableGap(from left: Range<Int>, to right: Range<Int>) -> TimeInterval {
            let gap = gap(from: left, to: right, in: runs)
            return gap <= splitGap ? gap : .infinity
        }

        for index in pending.indices {
            let group = pending[index]
            let first = runs[group.lowerBound]
            let last = runs[group.upperBound - 1]
            guard !first.isOngoing, last.end.timeIntervalSince(first.start) < preferredBlockSpan else {
                merged.append(group)
                continue
            }

            let next = index + 1 < pending.count ? pending[index + 1] : nil
            let previousGap = merged.last.map { joinableGap(from: $0, to: group) } ?? .infinity
            let nextGap = next.map { joinableGap(from: group, to: $0) } ?? .infinity
            if let previous = merged.last, previousGap.isFinite, previousGap <= nextGap {
                merged[merged.count - 1] = previous.lowerBound..<group.upperBound
            } else if let next, nextGap.isFinite {
                pending[index + 1] = group.lowerBound..<next.upperBound
            } else {
                merged.append(group)
            }
        }
        return merged
    }

    private struct Run {
        let categoryID: String
        let start: Date
        var end: Date
        var sessions: [ActivitySession]
        var isOngoing: Bool

        var span: TimeInterval { end.timeIntervalSince(start) }
    }

    /// Same-category runs, clipped to the day. A session that overlaps the previous run's time
    /// joins that run instead of starting a block that would overlap it.
    private static func runs(
        for sessions: [ActivitySession], dayStart: Date, dayEnd: Date, ongoingSessionID: String?
    ) -> [Run] {
        let ordered = sessions
            .filter { !$0.isBreak && $0.endedAt > $0.startedAt }
            .sorted { left, right in
                left.startedAt == right.startedAt ? left.id < right.id : left.startedAt < right.startedAt
            }
        var runs: [Run] = []
        for session in ordered {
            var start = max(session.startedAt, dayStart)
            let end = min(session.endedAt, dayEnd)
            guard end > start else { continue }
            let isOngoing = session.id == ongoingSessionID
            if let last = runs.last {
                start = max(start, last.end)
                let sameCategory = last.categoryID == session.category.id && !last.isOngoing && !isOngoing
                if end <= start || (sameCategory && start.timeIntervalSince(last.end) <= splitGap) {
                    runs[runs.count - 1].end = max(last.end, end)
                    runs[runs.count - 1].sessions.append(session)
                    runs[runs.count - 1].isOngoing = last.isOngoing || isOngoing
                    continue
                }
            }
            runs.append(Run(categoryID: session.category.id, start: start, end: end, sessions: [session], isOngoing: isOngoing))
        }
        return runs
    }

    /// Vertical placement of blocks on an hour grid. Each block is at least `minimumHeight`
    /// tall, and blocks never overlap: a block starts at least `spacing` below the one before.
    /// A block pushed down by a short neighbor keeps its real bottom edge when it can.
    public static func frames(
        for blocks: [ActivityTimelineBlock], dayStart: Date, pointsPerHour: Double,
        minimumHeight: Double, spacing: Double
    ) -> [(top: Double, height: Double)] {
        var frames: [(top: Double, height: Double)] = []
        var previousBottom = -Double.infinity
        for block in blocks {
            let naturalTop = block.start.timeIntervalSince(dayStart) / 3600 * pointsPerHour
            let naturalBottom = block.end.timeIntervalSince(dayStart) / 3600 * pointsPerHour - spacing
            let top = max(naturalTop, previousBottom + spacing)
            let bottom = max(top + minimumHeight, naturalBottom)
            frames.append((top, bottom - top))
            previousBottom = bottom
        }
        return frames
    }
}

extension ActivityCategoryTotal {
    /// Longest first, then by name and id so ties are stable.
    static func sorted(_ totals: [ActivityCategoryTotal]) -> [ActivityCategoryTotal] {
        totals.sorted { left, right in
            if left.seconds != right.seconds { return left.seconds > right.seconds }
            if left.category.name != right.category.name { return left.category.name < right.category.name }
            return left.id < right.id
        }
    }
}
