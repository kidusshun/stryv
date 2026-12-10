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
