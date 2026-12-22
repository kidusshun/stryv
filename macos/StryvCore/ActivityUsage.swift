import Foundation

public enum ActivityUsageID: Hashable, Sendable {
    case appBundle(String)
    case appName(String)
    case website(String)

    public var isWebsite: Bool {
        if case .website = self { return true }
        return false
    }

    static func app(named name: String, bundleIdentifier: String) -> Self {
        let bundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return bundle.isEmpty ? .appName(name) : .appBundle(bundle.lowercased())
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

    /// The device every session came from, or nil when they came from more than one.
    public var device: ActivityDeviceKind? {
        guard let first = sessions.first?.device else { return nil }
        return sessions.allSatisfy { $0.device == first } ? first : nil
    }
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

/// App and website detail alongside a breakdown that counts each active session once.
public struct ActivityUsageDay: Sendable {
    public let apps: [ActivityUsage]
    public let websites: [ActivityUsage]
    /// Time with a known domain belongs to that website. Other time belongs to the app.
    public let combined: [ActivityUsage]
    public let activeTotals: [ActivityCategoryTotal]

    public init(sessions: [ActivitySession]) {
        let activeSessions = sessions.filter { !$0.isBreak && $0.endedAt > $0.startedAt }
        var appSessions: [ActivityUsageID: [ActivitySession]] = [:]
        var appOnlySessions: [ActivityUsageID: [ActivitySession]] = [:]
        var websiteSessions: [ActivityUsageID: [ActivitySession]] = [:]

        for session in activeSessions {
            let appID = ActivityUsageID.app(named: session.appName, bundleIdentifier: session.bundleIdentifier)
            appSessions[appID, default: []].append(session)
            if let website = session.domain.flatMap(DomainRules.normalize) {
                websiteSessions[.website(website), default: []].append(session)
            } else {
                appOnlySessions[appID, default: []].append(session)
            }
        }

        apps = Self.ranked(appSessions)
        websites = Self.ranked(websiteSessions)
        let appOnly = apps.compactMap { app -> ActivityUsage? in
            guard let sessions = appOnlySessions[app.id] else { return nil }
            return sessions.count == app.sessions.count ? app : Self.usage(for: app.id, sessions: sessions)
        }
        combined = Self.ranked(appOnly + websites)
        activeTotals = ActivityCategoryTotal.ranked(in: activeSessions)
    }

    public func item(for id: ActivityUsageID) -> ActivityUsage? {
        (id.isWebsite ? websites : apps).first { $0.id == id }
    }

    /// The most-used apps and sites in one category, measured by time spent in that category.
    public func topItems(in categoryID: String, limit: Int = 5) -> [ActivityUsage] {
        guard limit > 0 else { return [] }
        let items = combined.compactMap { item -> ActivityUsage? in
            let sessions = item.sessions.filter { $0.category.id == categoryID }
            guard !sessions.isEmpty else { return nil }
            return sessions.count == item.sessions.count ? item : Self.usage(for: item.id, sessions: sessions)
        }
        return Array(Self.ranked(items).prefix(limit))
    }

    private static func ranked(_ groups: [ActivityUsageID: [ActivitySession]]) -> [ActivityUsage] {
        ranked(groups.compactMap { usage(for: $0.key, sessions: $0.value) })
    }

    private static func ranked(_ items: [ActivityUsage]) -> [ActivityUsage] {
        items.sorted { left, right in
            if left.seconds != right.seconds { return left.seconds > right.seconds }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return left.sessions[0].id < right.sessions[0].id
        }
    }

    private static func usage(for id: ActivityUsageID, sessions: [ActivitySession]) -> ActivityUsage? {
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
