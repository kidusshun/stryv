import Foundation

public enum TrackingStatus: Equatable {
    case recording, paused, needsAccessibility, demo, unavailable
}

public struct ActivityCategory: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    public let colorHex: String
    public let isSystem: Bool

    public init(id: String, name: String, colorHex: String, isSystem: Bool = false) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isSystem = isSystem
    }
}

public enum ActivityMatchField: String, CaseIterable, Codable, Sendable {
    case appName, bundleIdentifier, domain, windowTitle
    case exactDomain, appBundleWithoutWebsite, appNameWithoutWebsite

    public var isWebsite: Bool { self == .domain || self == .exactDomain }

    public var label: String {
        switch self {
        case .appName: "App name"
        case .bundleIdentifier: "Bundle identifier"
        case .domain: "Website domain"
        case .windowTitle: "Window title"
        case .exactDomain: "Exact website"
        case .appBundleWithoutWebsite: "App bundle outside websites"
        case .appNameWithoutWebsite: "App name outside websites"
        }
    }

    public func normalizedPattern(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 255 else { return nil }
        switch self {
        case .domain, .exactDomain: return DomainRules.normalize(trimmed)
        default: return trimmed
        }
    }

    public func matches(_ pattern: String, activity: ActivityIdentity) -> Bool {
        switch self {
        case .appName:
            activity.appName.containsIgnoringCase(pattern)
        case .bundleIdentifier:
            activity.bundleIdentifier.equalsIgnoringCase(pattern)
        case .domain:
            activity.domain.map { DomainRules.matchingDomain(for: $0, in: [pattern]) != nil } ?? false
        case .windowTitle:
            activity.windowTitle?.containsIgnoringCase(pattern) ?? false
        case .exactDomain:
            activity.domain.flatMap(DomainRules.normalize) == pattern
        case .appBundleWithoutWebsite:
            activity.domain.flatMap(DomainRules.normalize) == nil
                && activity.bundleIdentifier.trimmed.equalsIgnoringCase(pattern)
        case .appNameWithoutWebsite:
            activity.domain.flatMap(DomainRules.normalize) == nil
                && activity.bundleIdentifier.trimmed.isEmpty
                && activity.appName.trimmed.equalsIgnoringCase(pattern)
        }
    }
}

public struct ActivityIdentity: Equatable, Sendable {
    public let appName: String
    public let bundleIdentifier: String
    public let windowTitle: String?
    public let domain: String?
    public let isBreak: Bool

    public init(appName: String, bundleIdentifier: String, windowTitle: String? = nil, domain: String? = nil, isBreak: Bool = false) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
        self.domain = domain
        self.isBreak = isBreak
    }

    public static let idle = ActivityIdentity(appName: "Break", bundleIdentifier: "", isBreak: true)
}

public struct ActivityRule: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    public let field: ActivityMatchField
    public let pattern: String
    public let categoryID: String
    public let isEnabled: Bool

    public init(id: String, name: String, field: ActivityMatchField, pattern: String, categoryID: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.field = field
        self.pattern = pattern
        self.categoryID = categoryID
        self.isEnabled = isEnabled
    }
}

public struct ActivityIntent: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    public let categoryID: String
    public let startedAt: Date
    public let endsAt: Date
    public let field: ActivityMatchField?
    public let pattern: String?
    /// Site selections for new website-scoped sessions. Older sessions keep their single pattern.
    public let websiteDomains: [String]?

    public init(
        id: String, name: String, categoryID: String, startedAt: Date, endsAt: Date,
        field: ActivityMatchField?, pattern: String?, websiteDomains: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.categoryID = categoryID
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.field = field
        self.pattern = pattern
        self.websiteDomains = websiteDomains
    }

    public func matches(_ activity: ActivityIdentity, at date: Date) -> Bool {
        guard date >= startedAt, date < endsAt else { return false }
        if let websiteDomains {
            guard let field, field.isWebsite else { return false }
            return websiteDomains.contains { field.matches($0, activity: activity) }
        }
        if let field, let pattern { return field.matches(pattern, activity: activity) }
        return field == nil && pattern == nil
    }
}

public enum ActivityBrowser {
    public static let bundleIdentifiers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX",
        "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "app.zen-browser.zen",
        "com.kagi.kagimacOS",
        ArdiaWindow.bundleIdentifier,
    ]

    private static let normalizedBundleIdentifiers = Set(bundleIdentifiers.map { $0.lowercased() })

    public static func isBrowser(bundleIdentifier: String) -> Bool {
        normalizedBundleIdentifiers.contains(bundleIdentifier.lowercased())
    }
}

public enum ActivityClassifier {
    public static func categoryID(
        for activity: ActivityIdentity, at date: Date, rules: [ActivityRule], intent: ActivityIntent?,
        browsingCategoryID: String?
    ) -> String {
        if activity.isBreak { return ActivityDefaults.breakID }
        if let intent, intent.matches(activity, at: date) { return intent.categoryID }
        if let rule = rules.first(where: { $0.isEnabled && $0.field.matches($0.pattern, activity: activity) }) {
            return rule.categoryID
        }
        if let browsingCategoryID,
           activity.domain?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
           ActivityBrowser.isBrowser(bundleIdentifier: activity.bundleIdentifier) {
            return browsingCategoryID
        }
        return ActivityDefaults.uncategorizedID
    }
}

/// One visit, or a piece of one. Immutable. A class, because the dashboard groups the same
/// visits by app, website, category and block, and each of those lists only points to them.
public final class ActivitySession: Identifiable, Sendable {
    /// Unique among the sessions shown together. A visit counted in pieces gives each piece its own.
    public let id: String
    /// The saved visit this session shows, for changes such as moving it to another category.
    public let recordID: String
    public let startedAt: Date
    public let endedAt: Date
    public let appName: String
    public let bundleIdentifier: String
    public let windowTitle: String?
    public let domain: String?
    public let isBreak: Bool
    public let category: ActivityCategory
    public let device: ActivityDeviceKind

    public init(
        id: String, startedAt: Date, endedAt: Date, activity: ActivityIdentity, category: ActivityCategory,
        device: ActivityDeviceKind = .mac, recordID: String? = nil
    ) {
        self.id = id
        self.recordID = recordID ?? id
        self.startedAt = startedAt
        self.endedAt = endedAt
        appName = activity.appName
        bundleIdentifier = activity.bundleIdentifier
        windowTitle = activity.windowTitle
        domain = activity.domain
        isBreak = activity.isBreak
        self.category = category
        self.device = device
    }

    public var identity: ActivityIdentity {
        ActivityIdentity(
            appName: appName, bundleIdentifier: bundleIdentifier, windowTitle: windowTitle,
            domain: domain, isBreak: isBreak
        )
    }

    /// The same visit over a shorter span, keeping where it came from.
    public func clipped(from start: Date, to end: Date, id: String? = nil) -> ActivitySession {
        ActivitySession(
            id: id ?? self.id, startedAt: start, endedAt: end, activity: identity, category: category,
            device: device, recordID: recordID
        )
    }
}

public struct ActivityCategoryTotal: Identifiable, Sendable {
    public var id: String { category.id }
    public let category: ActivityCategory
    public let seconds: TimeInterval

    static func ranked(in sessions: [ActivitySession]) -> [ActivityCategoryTotal] {
        var totals = CategoryTotals()
        for session in sessions {
            totals.add(session.endedAt.timeIntervalSince(session.startedAt), to: session.category)
        }
        return totals.ranked
    }
}

/// Adds up time per category. There are few categories and visits come in runs of the same
/// one, so a short list is faster than a dictionary.
struct CategoryTotals {
    private var categories: [ActivityCategory] = []
    private var seconds: [TimeInterval] = []
    private var latest = 0

    mutating func add(_ time: TimeInterval, to category: ActivityCategory) {
        if latest >= categories.count || categories[latest].id != category.id {
            if let index = categories.firstIndex(where: { $0.id == category.id }) {
                latest = index
            } else {
                latest = categories.count
                categories.append(category)
                seconds.append(0)
            }
        }
        seconds[latest] += time
    }

    /// Longest first, then by name and id so ties are stable.
    var ranked: [ActivityCategoryTotal] {
        ActivityCategoryTotal.sorted(zip(categories, seconds).map { ActivityCategoryTotal(category: $0, seconds: $1) })
    }
}

public struct ActivityDay: Sendable {
    public let date: Date
    public let sessions: [ActivitySession]
    public let totals: [ActivityCategoryTotal]
    public let ongoingSessionID: String?

    public init(date: Date, sessions: [ActivitySession], ongoingSessionID: String? = nil) {
        self.date = date
        self.sessions = sessions
        self.ongoingSessionID = ongoingSessionID
        totals = ActivityCategoryTotal.ranked(in: sessions)
    }
}

public enum ActivityDefaults {
    public static let breakID = "break"
    public static let uncategorizedID = "uncategorized"
    public static let browsingCategory = ActivityCategory(id: "browsing", name: "Browsing", colorHex: "#83C0A6")

    public static let categories: [ActivityCategory] = [
        .init(id: "work", name: "Work", colorHex: "#95B99B"),
        .init(id: "creative", name: "Creative", colorHex: "#CCA4DA"),
        .init(id: "learning", name: "Learning", colorHex: "#91BCE5"),
        .init(id: "communication", name: "Communication", colorHex: "#DBB581"),
        .init(id: "personal", name: "Personal", colorHex: "#A5A6DC"),
        .init(id: "entertainment", name: "Entertainment", colorHex: "#E59893"),
        browsingCategory,
        .init(id: breakID, name: "Break", colorHex: "#8E9A9D", isSystem: true),
        .init(id: uncategorizedID, name: "Uncategorized", colorHex: "#B2A99E", isSystem: true),
    ]

    public static let rules: [ActivityRule] = [
        .init(id: "github", name: "GitHub", field: .domain, pattern: "github.com", categoryID: "work"),
        .init(id: "figma-site", name: "Figma website", field: .domain, pattern: "figma.com", categoryID: "creative"),
        .init(id: "apple-docs", name: "Apple Developer", field: .domain, pattern: "developer.apple.com", categoryID: "learning"),
        .init(id: "youtube-studio", name: "YouTube Studio", field: .domain, pattern: "studio.youtube.com", categoryID: "work"),
        .init(id: "youtube", name: "YouTube", field: .domain, pattern: "youtube.com", categoryID: "entertainment"),
        .init(id: "instagram", name: "Instagram", field: .domain, pattern: "instagram.com", categoryID: "entertainment"),
        .init(id: "tiktok", name: "TikTok", field: .domain, pattern: "tiktok.com", categoryID: "entertainment"),
        .init(id: "xcode", name: "Xcode", field: .bundleIdentifier, pattern: "com.apple.dt.Xcode", categoryID: "work"),
        .init(id: "vscode", name: "Visual Studio Code", field: .bundleIdentifier, pattern: "com.microsoft.VSCode", categoryID: "work"),
        .init(id: "figma", name: "Figma", field: .bundleIdentifier, pattern: "com.figma.Desktop", categoryID: "creative"),
        .init(id: "slack", name: "Slack", field: .bundleIdentifier, pattern: "com.tinyspeck.slackmacgap", categoryID: "communication"),
        .init(id: "mail", name: "Mail", field: .bundleIdentifier, pattern: "com.apple.mail", categoryID: "communication"),
        .init(id: "zoom", name: "Zoom", field: .bundleIdentifier, pattern: "us.zoom.xos", categoryID: "communication"),
        .init(id: "photos", name: "Photos", field: .bundleIdentifier, pattern: "com.apple.Photos", categoryID: "personal"),
    ]
}
