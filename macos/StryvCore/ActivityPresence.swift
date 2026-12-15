import Foundation

/// Decides when the user has stepped away, and since when.
///
/// Presence lasts until the last input, or until the last time the front app was seen holding
/// the display awake (video and calls need no input). Idle time is backdated to that moment, so
/// the wait before a break doesn't count as app usage.
public struct ActivityPresence: Sendable {
    public enum Verdict: Equatable, Sendable {
        case active(checkAgainIn: TimeInterval)
        case idle(since: Date)
    }

    public static let idleThreshold: TimeInterval = 5 * 60
    /// How often to look again once only playback shows that the user is here.
    public static let playbackCheckInterval: TimeInterval = 30

    /// When the current active stretch began. Nil while idle or suspended.
    private var activeSince: Date?
    private var lastPlayback: Date?

    public init() {}

    /// Tracking stopped or the Mac slept. Nothing before this counts toward the next stretch.
    public mutating func suspend() {
        activeSince = nil
        lastPlayback = nil
    }

    /// `holdsDisplayAwake` is only asked once input alone no longer shows presence.
    public mutating func evaluate(
        at now: Date, secondsSinceInput: TimeInterval, isLocked: Bool = false, holdsDisplayAwake: () -> Bool
    ) -> Verdict {
        let lastInput = now.addingTimeInterval(-max(0, secondsSinceInput))
        let isPastThreshold = secondsSinceInput >= Self.idleThreshold
        // Playback keeps an active stretch going. Only input starts one.
        if !isLocked, isPastThreshold, activeSince != nil, holdsDisplayAwake() { lastPlayback = now }
        let lastPresent = lastPlayback.map { max($0, lastInput) } ?? lastInput
        let remaining = Self.idleThreshold - now.timeIntervalSince(lastPresent)

        guard !isLocked, remaining > 0 else {
            // Never reach back before this stretch: earlier time was already recorded.
            let since = activeSince.map { min(now, max($0, lastPresent)) } ?? now
            suspend()
            return .idle(since: since)
        }
        if activeSince == nil { activeSince = now }
        return .active(checkAgainIn: isPastThreshold ? min(remaining, Self.playbackCheckInterval) : remaining)
    }
}
