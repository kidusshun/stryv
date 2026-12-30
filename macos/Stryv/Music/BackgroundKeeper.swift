import AppKit

/// Keeps another app in the background while Stryv makes it do something. Spotify comes to the
/// front each time it's told what to play, sometimes twice, and there's no way to ask it not to.
/// This hides it the moment it does, and puts the app you're using back in front.
@MainActor
final class BackgroundKeeper {
    private let bundleID: String
    private var front: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []
    private var firstHidden: Date?
    private var settlesAt = Date.distantPast
    /// You opened the app yourself meanwhile, so it stays.
    private var isReleased = false

    /// Nil when the app is already in front, where it can stay.
    init?(bundleID: String) {
        front = NSWorkspace.shared.frontmostApplication
        guard front?.bundleIdentifier != bundleID else { return nil }
        self.bundleID = bundleID
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated { self?.handle(name, from: app) }
            })
        }
    }

    deinit {
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    private func handle(_ name: Notification.Name, from app: NSRunningApplication) {
        guard app.bundleIdentifier == bundleID else {
            // You switched apps, unless it's the focus moving because of what's done below.
            if name == NSWorkspace.didActivateApplicationNotification, Date() > settlesAt { front = app }
            return
        }
        guard !isReleased else { return }
        if let firstHidden, Self.wasJustClicked(since: firstHidden) {
            isReleased = true
            return
        }
        if firstHidden == nil { firstHidden = Date() }
        settlesAt = Date().addingTimeInterval(0.6)
        // Hiding passes the focus on a moment later, not always to the right app, and can come
        // just before the window appears. So this checks again.
        for delay in [0, 0.03, 0.08, 0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, front] in
                guard self?.isReleased != true else { return }
                if !app.isHidden { app.hide() }
                if front == .current {
                    if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
                } else if app.isActive {
                    front?.activate()
                }
            }
        }
    }

    /// A click just before the app came forward, such as on its Dock icon, means it was you. The
    /// click that started the music came before `date`.
    private static func wasJustClicked(since date: Date) -> Bool {
        let elapsed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        return elapsed < 0.6 && Date().addingTimeInterval(-elapsed) > date
    }
}
