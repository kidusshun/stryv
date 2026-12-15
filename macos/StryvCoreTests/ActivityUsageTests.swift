import Foundation
import Testing
@testable import StryvCore

struct ActivityUsageTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private let work = ActivityCategory(id: "work", name: "Work", colorHex: "#95B99B")
    private let learning = ActivityCategory(id: "learning", name: "Learning", colorHex: "#91BCE5")
    private let rest = ActivityCategory(id: ActivityDefaults.breakID, name: "Break", colorHex: "#8E9A9D", isSystem: true)

    @Test func websiteGroupsAcrossBrowsersAndKeepsSessionTitles() throws {
        let video = session("video", at: 0, duration: 18, activity: .init(
            appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "SwiftUI layout — YouTube",
            domain: "www.youtube.com"
        ), category: learning)
        let untitled = session("untitled", at: 30, duration: 12, activity: .init(
            appName: "Chrome", bundleIdentifier: "com.google.Chrome", domain: "YouTube.com"
        ), category: work)
        let docs = session("docs", at: 50, duration: 25, activity: .init(
            appName: "Safari", bundleIdentifier: "com.apple.safari", windowTitle: "SwiftUI",
            domain: "developer.apple.com"
        ), category: work)

        let sessions = [docs, untitled, video]
        let usage = ActivityUsageDay(sessions: sessions)
        let youtube = try #require(usage.item(for: .website("youtube.com")))
        #expect(usage.websites.map(\.name) == ["youtube.com", "developer.apple.com"])
        #expect(youtube.seconds == 30)
        #expect(youtube.firstUsed == start)
        #expect(youtube.lastUsed == start.addingTimeInterval(42))
        #expect(youtube.category == learning)
        #expect(youtube.sessions.map(\.id) == ["video", "untitled"])
        #expect(youtube.sessions.map(\.appName) == ["Safari", "Chrome"])
        #expect(youtube.sessions.map(\.windowTitle) == ["SwiftUI layout — YouTube", nil])

        let safari = try #require(usage.item(for: .appBundle("com.apple.safari")))
        #expect(safari.sessions.map(\.id) == ["video", "docs"])
        #expect(safari.seconds == 43)
        #expect(safari.category == work)
        #expect(ActivityDay(date: start, sessions: sessions).totals.reduce(0) { $0 + $1.seconds } == 55)
    }

    @Test func unnamedBundleUsesAppNameAndOnlyActualIdleIsExcluded() throws {
        let app = ActivityIdentity(appName: "Slack", bundleIdentifier: "", windowTitle: "#design")
        let sessions = [
            session("conversation", at: 0, duration: 60, activity: app, category: work),
            session("idle", at: 60, duration: 15, activity: .idle, category: rest),
            session("classified-as-break", at: 75, duration: 30, activity: app, category: rest),
            session("empty", at: 105, duration: 0, activity: app, category: work),
        ]
        let usage = ActivityUsageDay(sessions: sessions)
        let slack = try #require(usage.item(for: .appName("Slack")))
        #expect(usage.apps.map(\.name) == ["Slack"])
        #expect(usage.websites.isEmpty)
        #expect(slack.sessions.map(\.id) == ["conversation", "classified-as-break"])
        #expect(slack.sessions.first?.windowTitle == "#design")
        #expect(slack.seconds == 90)
        #expect(usage.activeTotals.reduce(0) { $0 + $1.seconds } == 90)
    }

    @Test func combinedBreakdownCountsSiteVisitsOnceAndExcludesIdleTime() throws {
        let sessions = [
            session("video", at: 0, duration: 40, activity: .init(
                appName: "Zen", bundleIdentifier: "app.zen-browser.zen", domain: "www.youtube.com"
            ), category: learning),
            session("new-tab", at: 40, duration: 20, activity: .init(
                appName: "Zen", bundleIdentifier: "app.zen-browser.zen"
            ), category: work),
            session("video-again", at: 60, duration: 10, activity: .init(
                appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "youtube.com"
            ), category: learning),
            session("editor", at: 70, duration: 30, activity: .init(
                appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode"
            ), category: work),
            session("idle", at: 100, duration: 200, activity: .idle, category: rest),
        ]
        let day = ActivityDay(date: start, sessions: sessions)
        let usage = ActivityUsageDay(sessions: day.sessions)

        #expect(usage.combined.map(\.name) == ["youtube.com", "Xcode", "Zen"])
        #expect(usage.combined.map(\.seconds) == [50, 30, 20])
        #expect(usage.combined.last?.sessions.map(\.id) == ["new-tab"])
        #expect(usage.item(for: .appBundle("app.zen-browser.zen"))?.seconds == 60)
        #expect(usage.activeTotals.map(\.seconds) == [50, 50])
        #expect(usage.activeTotals.allSatisfy { $0.id != ActivityDefaults.breakID })
        #expect(day.totals.first { $0.id == ActivityDefaults.breakID }?.seconds == 200)
        let blocks = ActivityTimeline.blocks(for: day.sessions, dayStart: start, dayEnd: start.addingTimeInterval(86_400))
        #expect(blocks.flatMap(\.sessions).map(\.id) == ["video", "new-tab", "video-again", "editor"])
        #expect(ActivityUsageDay(sessions: [sessions[4]]).combined.isEmpty)
        #expect(ActivityUsageDay(sessions: [sessions[4]]).activeTotals.isEmpty)
    }

    @Test func categoryRankingUsesOnlyMatchingTimeAndReturnsFiveItems() {
        let editor = ActivityIdentity(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode")
        let zen = ActivityIdentity(appName: "Zen", bundleIdentifier: "app.zen-browser.zen", domain: "www.youtube.com")
        let safari = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "youtube.com")
        let apps = (1...5).map { index in
            session(
                "app-\(index)", at: Double(index) * 10, duration: Double(index),
                activity: .init(appName: "App \(index)", bundleIdentifier: "app.\(index)"), category: work
            )
        }
        let usage = ActivityUsageDay(sessions: apps + [
            session("editor-work", at: 60, duration: 2, activity: editor, category: work),
            session("editor-learning", at: 70, duration: 30, activity: editor, category: learning),
            session("video-work", at: 110, duration: 7, activity: zen, category: work),
            session("video-work-again", at: 120, duration: 3, activity: safari, category: work),
            session("video-learning", at: 130, duration: 15, activity: safari, category: learning),
            session("idle", at: 150, duration: 60, activity: .idle, category: rest),
        ])

        let leaders = usage.topItems(in: work.id)
        #expect(leaders.map(\.name) == ["youtube.com", "App 5", "App 4", "App 3", "App 2"])
        #expect(leaders.map(\.seconds) == [10, 5, 4, 3, 2])
        #expect(leaders.first?.sessions.map(\.id) == ["video-work", "video-work-again"])
        #expect(usage.topItems(in: learning.id).map(\.seconds) == [30, 15])
        #expect(usage.topItems(in: rest.id).isEmpty)
        #expect(usage.topItems(in: work.id, limit: 0).isEmpty)
    }

    @Test func repeatedPageVisitsShareOneEntryAcrossBrowsersAndKeepTheirTimes() throws {
        let first = session("first", at: 0, duration: 20, activity: .init(
            appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: " SwiftUI layout — YouTube ",
            domain: "www.youtube.com"
        ), category: work)
        let otherPage = session("other", at: 20, duration: 35, activity: .init(
            appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "Swift Testing — YouTube",
            domain: "youtube.com"
        ), category: work)
        let revisit = session("revisit", at: 1_800, duration: 40, activity: .init(
            appName: "Zen", bundleIdentifier: "app.zen-browser.zen", windowTitle: "SwiftUI layout — YouTube",
            domain: "youtube.com"
        ), category: learning)

        let usage = ActivityUsageDay(sessions: [revisit, otherPage, first])
        let youtube = try #require(usage.item(for: .website("youtube.com")))
        #expect(youtube.entries.map(\.title) == ["SwiftUI layout — YouTube", "Swift Testing — YouTube"])
        let grouped = try #require(youtube.entries.first)
        #expect(grouped.id == .titled(domain: "youtube.com", title: "SwiftUI layout — YouTube"))
        #expect(grouped.sessions.map(\.id) == ["first", "revisit"])
        #expect(grouped.sessions.map(\.appName) == ["Safari", "Zen"])
        #expect(grouped.category == learning)
        #expect(grouped.firstUsed == start)
        #expect(grouped.lastUsed == start.addingTimeInterval(1_840))
        #expect(grouped.seconds == 60)
        #expect(youtube.sessions.map(\.id) == ["first", "other", "revisit"])
        #expect(youtube.entries.reduce(0) { $0 + $1.seconds } == youtube.seconds)
    }

    @Test func appEntriesGroupNamedWindowsAndKeepOtherDomainsAndUntitledVisitsSeparate() throws {
        let visits = [
            ActivityIdentity(appName: "Browser", bundleIdentifier: "browser", windowTitle: "Inbox"),
            ActivityIdentity(appName: "Browser", bundleIdentifier: "browser", windowTitle: "Inbox", domain: "first.example"),
            ActivityIdentity(appName: "Browser", bundleIdentifier: "browser", windowTitle: "Inbox", domain: "second.example"),
            ActivityIdentity(appName: "Browser", bundleIdentifier: "browser", windowTitle: "Inbox"),
            ActivityIdentity(appName: "Browser", bundleIdentifier: "browser"),
            ActivityIdentity(appName: "Browser", bundleIdentifier: "browser", windowTitle: " \n "),
        ]
        let sessions = visits.enumerated().map { index, identity in
            session("visit-\(index)", at: Double(index) * 30, duration: 30, activity: identity, category: work)
        }
        let browser = try #require(ActivityUsageDay(sessions: sessions).item(for: .appBundle("browser")))
        #expect(browser.entries.map(\.id) == [
            .titled(domain: nil, title: "Inbox"),
            .titled(domain: "first.example", title: "Inbox"),
            .titled(domain: "second.example", title: "Inbox"),
            .untitled(sessionID: "visit-4"),
            .untitled(sessionID: "visit-5"),
        ])
        #expect(browser.entries.first?.sessions.map(\.id) == ["visit-0", "visit-3"])
        #expect(browser.entries.first?.seconds == 60)
    }

    @Test func reviewGroupsOnlyUncategorizedVisitsAcrossBrowsers() {
        let zen = ActivityIdentity(appName: "Zen", bundleIdentifier: "app.zen-browser.zen", domain: "www.example.org")
        let safari = ActivityIdentity(appName: "Safari", bundleIdentifier: "com.apple.Safari", domain: "example.org")
        let editor = ActivityIdentity(appName: "Editor", bundleIdentifier: "com.example.Editor")
        let unknown = ActivityCategory(id: ActivityDefaults.uncategorizedID, name: "Uncategorized", colorHex: "#B2A99E")
        let items = ActivityReviewItem.ranked(in: [
            session("site-1", at: 0, duration: 40, activity: zen, category: unknown),
            session("categorized", at: 45, duration: 90, activity: zen, category: work),
            session("site-2", at: 150, duration: 10, activity: safari, category: unknown),
            session("app", at: 200, duration: 35, activity: editor, category: unknown),
            session("empty", at: 240, duration: 0, activity: editor, category: unknown),
            session("idle", at: 250, duration: 60, activity: .idle, category: unknown),
        ])

        #expect(items.map(\.name) == ["example.org", "Editor"])
        #expect(items.map(\.seconds) == [50, 35])
        #expect(items.map(\.visits) == [2, 1])
        #expect(items.first?.lastUsed == start.addingTimeInterval(160))
    }

    @Test func reviewRulesMatchOnlyTheWebsiteOrAppEntry() throws {
        let zen = ActivityIdentity(appName: "Zen", bundleIdentifier: "app.zen-browser.zen")
        let page = ActivityIdentity(appName: "Zen", bundleIdentifier: zen.bundleIdentifier, domain: "www.example.org")
        let subdomain = ActivityIdentity(appName: "Zen", bundleIdentifier: zen.bundleIdentifier, domain: "docs.example.org")
        let unnamed = ActivityIdentity(appName: "Editor", bundleIdentifier: "")
        let similar = ActivityIdentity(appName: "Editor Preview", bundleIdentifier: "")
        let unknown = ActivityCategory(id: ActivityDefaults.uncategorizedID, name: "Uncategorized", colorHex: "#B2A99E")
        let items = ActivityReviewItem.ranked(in: [zen, page, unnamed].enumerated().map { index, activity in
            session("visit-\(index)", at: Double(index) * 20, duration: 10, activity: activity, category: unknown)
        })
        let rules = try items.map { item in
            let match = try #require(item.match)
            return ActivityRule(id: item.name, name: item.name, field: match.field, pattern: match.pattern, categoryID: work.id)
        }
        let encoded = try JSONEncoder().encode(rules)
        #expect(try JSONDecoder().decode([ActivityRule].self, from: encoded) == rules)
        for rule in rules {
            let names = [zen, page, subdomain, unnamed, similar].enumerated().filter {
                rule.field.matches(rule.pattern, activity: $0.element)
            }.map(\.offset)
            switch rule.field {
            case .appBundleWithoutWebsite: #expect(names == [0])
            case .exactDomain: #expect(names == [1])
            case .appNameWithoutWebsite: #expect(names == [3])
            default: Issue.record("Unexpected review match")
            }
        }
    }

    private func session(
        _ id: String, at offset: TimeInterval, duration: TimeInterval,
        activity: ActivityIdentity, category: ActivityCategory
    ) -> ActivitySession {
        let began = start.addingTimeInterval(offset)
        return ActivitySession(
            id: id, startedAt: began, endedAt: began.addingTimeInterval(duration),
            activity: activity, category: category
        )
    }
}
