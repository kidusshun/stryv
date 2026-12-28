import Foundation
import Testing
@testable import StryvCore

struct ActivityClassificationTests {
    private let time = Date(timeIntervalSinceReferenceDate: 10_000)
    private let video = ActivityIdentity(
        appName: "Safari", bundleIdentifier: "com.apple.Safari",
        windowTitle: "Swift examples", domain: "music.youtube.com"
    )

    @Test func starterRulesMatchSubdomainsButNotLookalikes() {
        #expect(category(for: video) == "entertainment")
        let lookalike = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "notyoutube.com")
        #expect(category(for: lookalike) == ActivityDefaults.uncategorizedID)
    }

    @Test func customPriorityAndDisabledRules() {
        let disabled = ActivityRule(
            id: "disabled", name: "Disabled", field: .appName, pattern: "Safari",
            categoryID: "personal", isEnabled: false
        )
        let research = ActivityRule(
            id: "research", name: "Learn Swift", field: .windowTitle, pattern: "SWIFT", categoryID: "learning"
        )
        let later = ActivityRule(
            id: "later", name: "Safari", field: .bundleIdentifier, pattern: "COM.APPLE.SAFARI", categoryID: "personal"
        )
        #expect(category(for: video, rules: [disabled, research, later]) == "learning")
        #expect(category(for: video, rules: [disabled, later, research]) == "personal")
    }

    @Test func scopedIntentTakesPriorityUntilTheExactDeadline() {
        let intent = ActivityIntent(
            id: "intent", name: "Research", categoryID: "learning",
            startedAt: time, endsAt: time.addingTimeInterval(60), field: .domain, pattern: "youtube.com"
        )
        #expect(category(for: video, intent: intent) == "learning")
        let github = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "github.com")
        #expect(category(for: github, intent: intent) == "work")
        #expect(ActivityClassifier.categoryID(
            for: video, at: intent.endsAt, rules: ActivityDefaults.rules, intent: intent,
            browsingCategoryID: ActivityDefaults.browsingCategory.id
        ) == "entertainment")
        #expect(ActivityClassifier.categoryID(
            for: video, at: time.addingTimeInterval(-1), rules: ActivityDefaults.rules, intent: intent,
            browsingCategoryID: ActivityDefaults.browsingCategory.id
        ) == "entertainment")
    }

    @Test func unscopedIntentLeavesBreaksAlone() {
        let intent = ActivityIntent(
            id: "intent", name: "Research", categoryID: "learning",
            startedAt: time, endsAt: time.addingTimeInterval(60), field: nil, pattern: nil
        )
        #expect(category(for: .idle, intent: intent) == ActivityDefaults.breakID)
        #expect(category(for: video, intent: intent) == "learning")
    }

    @Test func websiteIntentMatchesAnySelectedSiteAndKeepsItsMatchType() throws {
        let reddit = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "reddit.com")
        let github = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "github.com")
        for field in [ActivityMatchField.domain, .exactDomain] {
            let intent = ActivityIntent(
                id: "intent", name: "Learning", categoryID: "learning",
                startedAt: time, endsAt: time.addingTimeInterval(60),
                field: field, pattern: nil, websiteDomains: ["youtube.com", "reddit.com"]
            )
            let saved = try JSONDecoder().decode(ActivityIntent.self, from: JSONEncoder().encode(intent))
            #expect(saved == intent)
            #expect(category(for: reddit, intent: saved) == "learning")
            #expect(category(for: video, intent: saved) == (field == .domain ? "learning" : "entertainment"))
            #expect(category(for: github, intent: saved) == "work")
        }
    }

    @Test func savedSingleSiteIntentStillDecodesAndMatches() throws {
        let json = """
        {
          "id": "intent", "name": "Research", "categoryID": "learning",
          "startedAt": 10000, "endsAt": 10060, "field": "domain", "pattern": "youtube.com"
        }
        """
        let intent = try JSONDecoder().decode(ActivityIntent.self, from: Data(json.utf8))
        #expect(intent.websiteDomains == nil)
        #expect(category(for: video, intent: intent) == "learning")
    }

    @Test func browsingFallbackOnlyAppliesToBrowsersWithoutDomains() {
        for domain in [nil, "", " \t\n"] as [String?] {
            let browser = ActivityIdentity(appName: "Zen", bundleIdentifier: "APP.ZEN-BROWSER.ZEN", domain: domain)
            #expect(category(for: browser) == "browsing")
            #expect(category(for: browser, browsingCategoryID: nil) == ActivityDefaults.uncategorizedID)
        }
        let editor = ActivityIdentity(appName: "Editor", bundleIdentifier: "example.editor")
        #expect(category(for: editor) == ActivityDefaults.uncategorizedID)
    }

    @Test func explicitCategoryTakesPriorityOverBrowsingFallback() {
        let browser = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari")
        let rule = ActivityRule(
            id: "safari", name: "Safari", field: .bundleIdentifier, pattern: "com.apple.Safari", categoryID: "personal"
        )
        let intent = ActivityIntent(
            id: "intent", name: "Read", categoryID: "learning",
            startedAt: time, endsAt: time.addingTimeInterval(60), field: nil, pattern: nil
        )
        #expect(category(for: browser, rules: [rule]) == "personal")
        #expect(category(for: browser, intent: intent) == "learning")
    }

    @Test func dayTotalsGroupByCategoryAndOrderByDuration() throws {
        let work = try #require(ActivityDefaults.categories.first { $0.id == "work" })
        let rest = try #require(ActivityDefaults.categories.first { $0.id == ActivityDefaults.breakID })
        let sessions = [
            ActivitySession(id: "1", startedAt: time, endedAt: time + 15, activity: video, category: work),
            ActivitySession(id: "2", startedAt: time + 15, endedAt: time + 45, activity: .idle, category: rest),
            ActivitySession(id: "3", startedAt: time + 45, endedAt: time + 70, activity: video, category: work),
        ]
        let total = ActivityDay(date: time, sessions: sessions).totals
        #expect(total.map(\.id) == ["work", ActivityDefaults.breakID])
        #expect(total.map(\.seconds) == [40, 30])
    }

    private func category(
        for identity: ActivityIdentity, rules: [ActivityRule] = ActivityDefaults.rules, intent: ActivityIntent? = nil,
        browsingCategoryID: String? = ActivityDefaults.browsingCategory.id
    ) -> String {
        ActivityClassifier.categoryID(
            for: identity, at: time, rules: rules, intent: intent, browsingCategoryID: browsingCategoryID
        )
    }
}
