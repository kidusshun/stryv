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
        let bundle = bundleIdentifier.trimmed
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

    /// The windows or pages used, longest first. Worked out when asked for: only the detail
    /// of one app or website shows them.
    public var entries: [ActivityUsageEntry] { ActivityUsageDay.rankedEntries(in: sessions) }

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
        // The same few apps and sites come back all day, so each is resolved once.
        var appIDs: [String: ActivityUsageID] = [:]
        var websiteIDs: [String: ActivityUsageID?] = [:]

        for session in activeSessions {
            let appID: ActivityUsageID
            if let known = appIDs[session.bundleIdentifier] {
                appID = known
            } else {
                appID = .app(named: session.appName, bundleIdentifier: session.bundleIdentifier)
                // Without a bundle, the name identifies the app.
                if case .appBundle = appID { appIDs[session.bundleIdentifier] = appID }
            }
            appSessions[appID, default: []].append(session)
            var websiteID: ActivityUsageID?
            if let domain = session.domain {
                if let known = websiteIDs[domain] {
                    websiteID = known
                } else {
                    websiteID = DomainRules.normalize(domain).map(ActivityUsageID.website)
                    websiteIDs[domain] = .some(websiteID)
                }
            }
            if let websiteID {
                websiteSessions[websiteID, default: []].append(session)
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
        let ordered = sessions.inStartOrder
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
            firstUsed: first.startedAt, lastUsed: lastUsed, category: primaryCategory, sessions: ordered
        )
    }

    fileprivate static func rankedEntries(in sessions: [ActivitySession]) -> [ActivityUsageEntry] {
        let groups = Dictionary(grouping: sessions) { session -> ActivityUsageEntryID in
            guard let title = session.windowTitle?.trimmed, !title.isEmpty else {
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

extension Array where Element == ActivitySession {
    /// By start, then id. Visits are usually in order already, so this checks before sorting.
    var inStartOrder: [ActivitySession] {
        func precedes(_ left: ActivitySession, _ right: ActivitySession) -> Bool {
            left.startedAt == right.startedAt ? left.id < right.id : left.startedAt < right.startedAt
        }
        for index in indices.dropFirst() where precedes(self[index], self[index - 1]) {
            return sorted(by: precedes)
        }
        return self
    }
}
