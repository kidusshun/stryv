import Foundation

/// Where a session was recorded: on this Mac, or on an iPhone or iPad that shares Screen Time.
public enum ActivityDeviceKind: String, Codable, Sendable {
    case mac
    case phone
}

/// Which devices the calendar counts.
public enum ActivityDeviceFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case mac
    case phone

    public var id: String { rawValue }

    public func includes(_ device: ActivityDeviceKind) -> Bool {
        switch self {
        case .all: true
        case .mac: device == .mac
        case .phone: device == .phone
        }
    }

    /// The sessions this filter shows. With every device, time spent on the phone while the Mac
    /// was also recording counts once, as phone time: see `ActivityDevices.countingOverlapOnce`.
    public func sessions(_ sessions: [ActivitySession]) -> [ActivitySession] {
        switch self {
        case .all: ActivityDevices.countingOverlapOnce(sessions)
        case .mac, .phone: sessions.filter { includes($0.device) }
        }
    }
}

public enum ActivityDevices {
    /// Removes the parts of Mac sessions that overlap phone use, so screen time across devices
    /// counts each moment once.
    ///
    /// The phone takes the overlap because its sessions only run while an app is on screen in
    /// your hand. A Mac session can run on through up to five minutes without input, or while a
    /// video plays. A Mac session split by phone use becomes pieces with their own ids. The
    /// last piece keeps the original id, so a visit still being recorded stays recognizable.
    /// Breaks and phone sessions are kept as they are.
    public static func countingOverlapOnce(_ sessions: [ActivitySession]) -> [ActivitySession] {
        let phone = merged(sessions.filter { $0.device == .phone && !$0.isBreak && $0.endedAt > $0.startedAt })
        guard !phone.isEmpty else { return sessions }

        var result: [ActivitySession] = []
        result.reserveCapacity(sessions.count)
        for session in sessions {
            guard session.device == .mac, !session.isBreak, session.endedAt > session.startedAt else {
                result.append(session)
                continue
            }
            let pieces = uncovered(session.startedAt, session.endedAt, by: phone)
            if pieces.count == 1, pieces[0].start == session.startedAt, pieces[0].end == session.endedAt {
                result.append(session)
                continue
            }
            for (index, piece) in pieces.enumerated() {
                let isLast = index == pieces.count - 1
                result.append(session.clipped(
                    from: piece.start, to: piece.end, id: isLast ? session.id : "\(session.id)#\(index + 1)"
                ))
            }
        }
        return result
    }

    /// Phone intervals sorted and joined where they touch or overlap.
    private static func merged(_ sessions: [ActivitySession]) -> [DateInterval] {
        var intervals: [DateInterval] = []
        for session in sessions.sorted(by: { $0.startedAt < $1.startedAt }) {
            if let last = intervals.last, session.startedAt <= last.end {
                if session.endedAt > last.end {
                    intervals[intervals.count - 1] = DateInterval(start: last.start, end: session.endedAt)
                }
            } else {
                intervals.append(DateInterval(start: session.startedAt, end: session.endedAt))
            }
        }
        return intervals
    }

    /// The parts of `start..<end` outside every interval, in order.
    private static func uncovered(_ start: Date, _ end: Date, by intervals: [DateInterval]) -> [DateInterval] {
        // Binary search for the first interval that ends after `start`.
        var low = 0
        var high = intervals.count
        while low < high {
            let middle = (low + high) / 2
            if intervals[middle].end <= start { low = middle + 1 } else { high = middle }
        }
        var pieces: [DateInterval] = []
        var cursor = start
        var index = low
        while index < intervals.count, intervals[index].start < end {
            let interval = intervals[index]
            if interval.start > cursor { pieces.append(DateInterval(start: cursor, end: interval.start)) }
            cursor = max(cursor, interval.end)
            index += 1
        }
        if cursor < end { pieces.append(DateInterval(start: cursor, end: end)) }
        return pieces
    }
}
