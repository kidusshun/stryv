import Foundation

public enum ActivityUsageID: Hashable, Sendable {
    case appBundle(String)
    case appName(String)
    case website(String)

    public var isWebsite: Bool {
        if case .website = self { return true }
        return false
    }
}

public struct ActivityUsage: Identifiable, Sendable {
    public let id: ActivityUsageID
    public let name: String
    public let seconds: TimeInterval
    public let firstUsed: Date
    public let lastUsed: Date
    public let category: ActivityCategory
    public let sessions: [ActivitySession]
    public let entries: [ActivityUsageEntry]
}

public enum ActivityUsageEntryID: Hashable, Sendable {
    case titled(domain: String?, title: String)
    case untitled(sessionID: String)
}

/// One named window or page on a day, with its original visits in chronological order.
public struct ActivityUsageEntry: Identifiable, Sendable {
    public let id: ActivityUsageEntryID
    public let title: String?
    public let domain: String?
    public let seconds: TimeInterval
    public let firstUsed: Date
    public let lastUsed: Date
    public let category: ActivityCategory
    public let sessions: [ActivitySession]
}

/// Two ways to inspect the same sessions. A website session also appears under its browser.
public struct ActivityUsageDay: Sendable {
    public let apps: [ActivityUsage]
    public let websites: [ActivityUsage]

    public init(sessions: [ActivitySession]) {
        var appSessions: [ActivityUsageID: [ActivitySession]] = [:]
        var websiteSessions: [ActivityUsageID: [ActivitySession]] = [:]

        for session in sessions where !session.isBreak && session.endedAt > session.startedAt {
            let bundleID = session.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let appID: ActivityUsageID = bundleID.isEmpty ? .appName(session.appName) : .appBundle(bundleID.lowercased())
            appSessions[appID, default: []].append(session)
            if let website = session.domain.flatMap(DomainRules.normalize) {
                websiteSessions[.website(website), default: []].append(session)
            }
        }

        apps = Self.ranked(appSessions)
        websites = Self.ranked(websiteSessions)
    }

    public func item(for id: ActivityUsageID) -> ActivityUsage? {
        (id.isWebsite ? websites : apps).first { $0.id == id }
    }

    private static func ranked(_ groups: [ActivityUsageID: [ActivitySession]]) -> [ActivityUsage] {
        groups.compactMap { id, sessions in
            let ordered = sessions.sorted { left, right in
                left.startedAt == right.startedAt ? left.id < right.id : left.startedAt < right.startedAt
            }
            let totals = ActivityCategoryTotal.ranked(in: ordered)
            guard let first = ordered.first, let latest = ordered.last,
                  let lastUsed = ordered.lazy.map(\.endedAt).max(),
                  let primaryCategory = totals.first?.category else { return nil }
            let name: String
            if case .website(let domain) = id {
                name = domain
            } else {
                name = latest.appName
            }
            return ActivityUsage(
                id: id, name: name, seconds: totals.reduce(0) { $0 + $1.seconds },
                firstUsed: first.startedAt, lastUsed: lastUsed, category: primaryCategory,
                sessions: ordered, entries: rankedEntries(in: ordered)
            )
        }.sorted { left, right in
            if left.seconds != right.seconds { return left.seconds > right.seconds }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return left.sessions[0].id < right.sessions[0].id
        }
    }

    private static func rankedEntries(in sessions: [ActivitySession]) -> [ActivityUsageEntry] {
        let groups = Dictionary(grouping: sessions) { session -> ActivityUsageEntryID in
            guard let title = session.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                return .untitled(sessionID: session.id)
            }
            return .titled(domain: session.domain.flatMap(DomainRules.normalize), title: title)
        }

        return groups.compactMap { id, visits in
            let totals = ActivityCategoryTotal.ranked(in: visits)
            guard let first = visits.first, let lastUsed = visits.lazy.map(\.endedAt).max(),
                  let category = totals.first?.category else { return nil }
            let title: String?
            let domain: String?
            switch id {
            case .titled(let host, let value):
                title = value
                domain = host
            case .untitled:
                // Without a title, there is no reliable way to know whether two visits match.
                title = nil
                domain = first.domain.flatMap(DomainRules.normalize)
            }
            return ActivityUsageEntry(
                id: id, title: title, domain: domain, seconds: totals.reduce(0) { $0 + $1.seconds },
                firstUsed: first.startedAt, lastUsed: lastUsed, category: category, sessions: visits
            )
        }.sorted { left, right in
            if left.seconds != right.seconds { return left.seconds > right.seconds }
            if left.firstUsed != right.firstUsed { return left.firstUsed < right.firstUsed }
            return left.sessions[0].id < right.sessions[0].id
        }
    }
}
