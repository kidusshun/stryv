import Foundation
import Testing
@testable import StryvCore

struct ActivityPresenceTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func active(from minutes: Double = 0) -> ActivityPresence {
        var presence = ActivityPresence()
        _ = presence.evaluate(at: at(minutes), secondsSinceInput: 0) { false }
        return presence
    }

    @Test func breakStartsAtTheLastInput() {
        var presence = active()
        #expect(presence.evaluate(at: at(10), secondsSinceInput: 60) { false } == .active(checkAgainIn: 240))
        #expect(presence.evaluate(at: at(14), secondsSinceInput: 300) { false } == .idle(since: at(9)))
    }

    @Test func playbackIsOnlyCheckedAfterTheThreshold() {
        var presence = active()
        var checks = 0
        _ = presence.evaluate(at: at(4), secondsSinceInput: 240) { checks += 1; return true }
        #expect(checks == 0)
        #expect(presence.evaluate(at: at(5), secondsSinceInput: 300) { checks += 1; return true } == .active(checkAgainIn: 30))
        #expect(checks == 1)
    }

    @Test func playbackKeepsTheUserActiveUntilItEnds() {
        var presence = active()
        #expect(presence.evaluate(at: at(5), secondsSinceInput: 300) { true } == .active(checkAgainIn: 30))
        #expect(presence.evaluate(at: at(45), secondsSinceInput: 45 * 60) { true } == .active(checkAgainIn: 30))
        // A pause between videos doesn't end the stretch.
        #expect(presence.evaluate(at: at(45.5), secondsSinceInput: 45.5 * 60) { false } == .active(checkAgainIn: 30))
        #expect(presence.evaluate(at: at(49.75), secondsSinceInput: 49.75 * 60) { false } == .active(checkAgainIn: 15))
        #expect(presence.evaluate(at: at(50), secondsSinceInput: 50 * 60) { false } == .idle(since: at(45)))
    }

    @Test func playbackDoesNotEndABreak() {
        var presence = active()
        #expect(presence.evaluate(at: at(5), secondsSinceInput: 300) { false } == .idle(since: at(0)))
        #expect(presence.evaluate(at: at(6), secondsSinceInput: 360) { true } == .idle(since: at(6)))
        #expect(presence.evaluate(at: at(7), secondsSinceInput: 0) { true } == .active(checkAgainIn: 300))
    }

    @Test func lockingStartsTheBreakEvenDuringPlayback() {
        var presence = active()
        #expect(presence.evaluate(at: at(3), secondsSinceInput: 120, isLocked: true) { true } == .idle(since: at(1)))
        // Still locked: nothing to backdate.
        #expect(presence.evaluate(at: at(4), secondsSinceInput: 180, isLocked: true) { true } == .idle(since: at(4)))
    }

    @Test func idleTimeNeverReachesBackBeforeTheActiveStretch() {
        // Input from before tracking started, or from before the Mac slept, is too old to use.
        var presence = ActivityPresence()
        #expect(presence.evaluate(at: at(20), secondsSinceInput: 900) { false } == .idle(since: at(20)))
        _ = presence.evaluate(at: at(30), secondsSinceInput: 120) { false }
        #expect(presence.evaluate(at: at(33), secondsSinceInput: 300) { false } == .idle(since: at(30)))
        _ = presence.evaluate(at: at(40), secondsSinceInput: 0) { false }
        presence.suspend()
        #expect(presence.evaluate(at: at(60), secondsSinceInput: 1200) { false } == .idle(since: at(60)))
    }
}
