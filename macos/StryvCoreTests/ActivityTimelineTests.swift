import Foundation
import Testing
@testable import StryvCore

struct ActivityTimelineTests {
    private let dayStart = Date(timeIntervalSinceReferenceDate: 0)
    private var dayEnd: Date { dayStart.addingTimeInterval(86_400) }
    private let work = ActivityCategory(id: "work", name: "Work", colorHex: "#95B99B")
    private let chat = ActivityCategory(id: "communication", name: "Communication", colorHex: "#DBB581")
    private let fun = ActivityCategory(id: "entertainment", name: "Entertainment", colorHex: "#E59893")

    private let xcode = ActivityIdentity(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode")
    private let slack = ActivityIdentity(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap")
    private let youtube = ActivityIdentity(
        appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "Video", domain: "youtube.com"
    )

    /// Rapid switching across categories used to make one block per session, drawn as
    /// overlapping slivers. It now makes one mixed block with exact per-category time.
    @Test func rapidSwitchingAcrossCategoriesBecomesOneMixedBlock() throws {
        var sessions: [ActivitySession] = []
        var offset: TimeInterval = 9 * 3600
        let pattern: [(ActivityIdentity, ActivityCategory, TimeInterval)] = [
            (xcode, work, 50), (slack, chat, 12), (youtube, fun, 25), (xcode, work, 40), (slack, chat, 8),
        ]
        for index in 0..<40 {
            let (activity, category, duration) = pattern[index % pattern.count]
            sessions.append(session("s\(index)", at: offset, duration: duration, activity: activity, category: category))
            offset += duration
        }

        let blocks = ActivityTimeline.blocks(for: sessions.shuffled(), dayStart: dayStart, dayEnd: dayEnd)
        let block = try #require(blocks.first)
        #expect(blocks.count == 1)
        #expect(block.isMixed)
        #expect(block.id == "s0")
        #expect(block.sessions.map(\.id) == sessions.map(\.id))
        #expect(block.category == work)
        #expect(block.composition.map(\.category.id) == ["work", "entertainment", "communication"])
        #expect(block.seconds(in: "work") == 8 * 90)
        #expect(block.seconds(in: "entertainment") == 8 * 25)
        #expect(block.seconds(in: "communication") == 8 * 20)
        #expect(block.trackedSeconds == sessions.reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) })
        #expect(block.apps.map(\.name) == ["Xcode", "Safari", "Slack"])
        #expect(block.contains("communication"))
        #expect(!block.contains("learning"))
    }

    @Test func briefActivityJoinsThePreviousBlockWhenGapsTie() {
        let sessions = [
            session("code", at: 9 * 3600, duration: 40 * 60, activity: xcode, category: work),
            session("ping", at: 9 * 3600 + 40 * 60, duration: 30, activity: slack, category: chat),
            session("watching", at: 9 * 3600 + 40 * 60 + 30, duration: 25 * 60, activity: youtube, category: fun),
        ]
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        #expect(blocks.map { $0.sessions.map(\.id) } == [["code", "ping"], ["watching"]])
        #expect(blocks.map(\.isMixed) == [true, false])
        #expect(blocks[0].category == work)
        #expect(blocks[0].trackedSeconds == 40 * 60 + 30)
    }

    @Test func shortBlocksThatUsedToStandAloneJoinTheirClosestNeighbor() {
        let sessions = [
            session("code", at: 0, duration: 30 * 60, activity: xcode, category: work),
            session("chat", at: 34 * 60, duration: 14 * 60, activity: slack, category: chat),
            session("video", at: 49 * 60, duration: 25 * 60, activity: youtube, category: fun),
        ]
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        #expect(blocks.map { $0.sessions.map(\.id) } == [["code"], ["chat", "video"]])
        #expect(blocks[1].category == fun)
        #expect(blocks[1].trackedSeconds == 39 * 60)
        #expect(blocks[1].span == 40 * 60)
    }

    @Test func shortRunsGroupIntoAReadableBlock() {
        let sessions = [
            session("chat", at: 0, duration: 12 * 60, activity: slack, category: chat),
            session("code", at: 12 * 60, duration: 15 * 60, activity: xcode, category: work),
            session("isolated", at: 33 * 60, duration: 60, activity: youtube, category: fun),
        ]
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        let frames = ActivityTimeline.frames(for: blocks, dayStart: dayStart, pointsPerHour: 60, minimumHeight: 5, spacing: 1)
        #expect(blocks.map { $0.sessions.map(\.id) } == [["chat", "code"], ["isolated"]])
        #expect(frames.map(\.height) == [26, 5])
    }

    @Test(arguments: [true, false])
    func ongoingSessionStaysSeparateUntilItFinishes(sameCategory: Bool) {
        let sessions = [
            session("finished", at: 0, duration: 7 * 60, activity: xcode, category: work),
            session("current", at: 7 * 60, duration: 30, activity: slack, category: sameCategory ? work : chat),
        ]
        let liveBlocks = ActivityTimeline.blocks(
            for: sessions, dayStart: dayStart, dayEnd: dayEnd, ongoingSessionID: "current"
        )
        let finishedBlocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        #expect(liveBlocks.map { $0.sessions.map(\.id) } == [["finished"], ["current"]])
        #expect(finishedBlocks.map { $0.sessions.map(\.id) } == [["finished", "current"]])
    }

    @Test func sameCategoryJoinsAtAnyLengthUntilTheGapPassesFiveMinutes() {
        let hour: TimeInterval = 3600
        let sessions = [
            session("a", at: hour, duration: 2 * hour, activity: xcode, category: work),
            session("b", at: 3 * hour + 5 * 60, duration: 2 * hour, activity: xcode, category: work),
            session("c", at: 5 * hour + 5 * 60 + 5 * 60 + 1, duration: 2 * hour, activity: xcode, category: work),
        ]
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        #expect(blocks.map { $0.sessions.map(\.id) } == [["a", "b"], ["c"]])
        #expect(blocks[0].span == 4 * hour + 5 * 60)
        #expect(blocks[0].trackedSeconds == 4 * hour)
    }

    @Test func shortDetoursDoNotSplitALongStretch() {
        let sessions = [
            session("code", at: 0, duration: 40 * 60, activity: xcode, category: work),
            session("ping", at: 41 * 60, duration: 4 * 60, activity: slack, category: chat),
            session("more-code", at: 45 * 60, duration: 40 * 60, activity: xcode, category: work),
            session("video", at: 85 * 60, duration: 30 * 60, activity: youtube, category: fun),
            session("evening-code", at: 115 * 60, duration: 30 * 60, activity: xcode, category: work),
        ]
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        #expect(blocks.map { $0.sessions.map(\.id) } == [["code", "ping", "more-code"], ["video"], ["evening-code"]])
        #expect(blocks.map(\.category) == [work, fun, work])
        #expect(blocks[0].seconds(in: "communication") == 4 * 60)
    }

    @Test func clustersStopAtAnHourAndAtLongGaps() {
        var sessions: [ActivitySession] = []
        // Mostly work for an hour, then mostly video, with constant switching to chat.
        for index in 0..<100 {
            let isChat = !index.isMultiple(of: 2)
            let main = index < 60 ? work : fun
            sessions.append(session(
                "s\(index)", at: 10 * 3600 + Double(index) * 60 + (isChat ? 10 : 0), duration: isChat ? 50 : 70,
                activity: xcode, category: isChat ? chat : main
            ))
        }
        sessions.append(session("later", at: 10 * 3600 + 100 * 60 + 6 * 60, duration: 60, activity: slack, category: chat))

        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        #expect(blocks.map(\.sessions.count) == [60, 40, 1])
        #expect(blocks.allSatisfy { $0.span <= ActivityTimeline.maxClusterSpan })
        #expect(blocks.reduce(0) { $0 + $1.trackedSeconds } == 101 * 60)
    }

    @Test func blocksAreClippedToTheDayWithoutLosingRawSessions() throws {
        let sessions = [
            session("overnight", at: -600, duration: 1200, activity: xcode, category: work),
            session("late", at: 86_400 - 120, duration: 600, activity: slack, category: chat),
        ]
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        #expect(blocks.map(\.trackedSeconds) == [600, 120])
        #expect(blocks.first?.start == dayStart)
        #expect(blocks.last?.end == dayEnd)
        let first = try #require(blocks.first?.sessions.first)
        #expect(first.startedAt == dayStart.addingTimeInterval(-600))
    }

    @Test func overlappingRecordsNeverProduceOverlappingBlocks() {
        let sessions = [
            session("a", at: 3600, duration: 20 * 60, activity: xcode, category: work),
            session("b", at: 3600 + 10 * 60, duration: 30 * 60, activity: slack, category: chat),
            session("c", at: 3600 + 12 * 60, duration: 60, activity: youtube, category: fun),
        ]
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        for (previous, next) in zip(blocks, blocks.dropFirst()) {
            #expect(next.start >= previous.end)
        }
        #expect(blocks.flatMap(\.sessions).map(\.id).sorted() == ["a", "b", "c"])
    }

    /// Brief blocks get a minimum height. Placement pushes the next block down instead of
    /// drawing on top of it, including right at an hour line.
    @Test func framesNeverOverlapNearHourBoundaries() {
        var sessions: [ActivitySession] = []
        // Isolated brief sessions, too far apart to cluster, straddling 11:00.
        for index in 0..<6 {
            let category = index.isMultiple(of: 2) ? work : chat
            sessions.append(session("brief\(index)", at: 11 * 3600 - 20 * 60 + Double(index) * 6 * 60 + 340, duration: 20, activity: slack, category: category))
        }
        sessions.append(session("focus", at: 11 * 3600 + 20 * 60, duration: 45 * 60, activity: xcode, category: work))
        let blocks = ActivityTimeline.blocks(for: sessions, dayStart: dayStart, dayEnd: dayEnd)
        let frames = ActivityTimeline.frames(for: blocks, dayStart: dayStart, pointsPerHour: 60, minimumHeight: 5, spacing: 1)

        #expect(frames.count == blocks.count)
        #expect(frames.allSatisfy { $0.height >= 5 })
        for (previous, next) in zip(frames, frames.dropFirst()) {
            #expect(next.top >= previous.top + previous.height + 1)
        }
        let focus = frames[frames.count - 1]
        #expect(abs(focus.top + focus.height - (11 * 60 + 65 - 1)) < 0.001)
    }

    private func session(
        _ id: String, at offset: TimeInterval, duration: TimeInterval,
        activity: ActivityIdentity, category: ActivityCategory
    ) -> ActivitySession {
        let began = dayStart.addingTimeInterval(offset)
        return ActivitySession(
            id: id, startedAt: began, endedAt: began.addingTimeInterval(duration),
            activity: activity, category: category
        )
    }
}
