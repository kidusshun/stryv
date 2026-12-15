import Foundation

public struct ActivityReviewItem: Identifiable, Sendable {
    public let id: ActivityUsageID
    public let name: String
    public let seconds: TimeInterval
    public let visits: Int
    public let lastUsed: Date

    public var canSaveRule: Bool { match != nil }

    public var match: (field: ActivityMatchField, pattern: String)? {
        let field: ActivityMatchField
        let value: String
        switch id {
        case .website(let domain): (field, value) = (.exactDomain, domain)
        case .appBundle(let bundle): (field, value) = (.appBundleWithoutWebsite, bundle)
        case .appName(let name): (field, value) = (.appNameWithoutWebsite, name)
        }
        return field.normalizedPattern(value).map { (field, $0) }
    }

    public static func identity(for activity: ActivityIdentity) -> ActivityUsageID {
        if let domain = activity.domain.flatMap(DomainRules.normalize) { return .website(domain) }
        let app = ActivityUsageID.app(named: activity.appName, bundleIdentifier: activity.bundleIdentifier)
        // Match bundle-less app names case-insensitively in both the queue and its rules.
        if case .appName(let name) = app {
            return .appName(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return app
    }

    public static func includes(
        _ activity: ActivityIdentity, categoryID: String, knownCategories: Set<String>,
        startedAt: Date, endedAt: Date
    ) -> Bool {
        !activity.isBreak && (categoryID == ActivityDefaults.uncategorizedID || !knownCategories.contains(categoryID))
            && endedAt > startedAt
    }

    public static func ranked(in sessions: [ActivitySession]) -> [Self] {
        var items: [ActivityUsageID: Self] = [:]
        for session in sessions where !session.isBreak && session.category.id == ActivityDefaults.uncategorizedID
            && session.endedAt > session.startedAt {
            let activity = ActivityIdentity(appName: session.appName, bundleIdentifier: session.bundleIdentifier, domain: session.domain)
            let id = identity(for: activity)
            let previous = items[id]
            let name: String
            if case .website(let domain) = id {
                name = domain
            } else {
                name = if let previous, previous.lastUsed > session.endedAt { previous.name } else { session.appName }
            }
            items[id] = Self(
                id: id, name: name, seconds: (previous?.seconds ?? 0) + session.endedAt.timeIntervalSince(session.startedAt),
                visits: (previous?.visits ?? 0) + 1, lastUsed: max(previous?.lastUsed ?? session.endedAt, session.endedAt)
            )
        }
        return items.values.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            if $0.lastUsed != $1.lastUsed { return $0.lastUsed > $1.lastUsed }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
