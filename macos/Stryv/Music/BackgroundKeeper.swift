import AppKit

/// Keeps another app in the background while Stryv makes it do something. Spotify shows its
/// window, usually in front, each time it's told what to play. This puts it back where it was,
/// and the app you're using back in front.
@MainActor
final class BackgroundKeeper {
    private let bundleID: String
    /// Whether the app had no window on screen, so it should be hidden again.
    private let hides: Bool
    private var front: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []
    /// Each kind of event is undone once. After that, it's you opening the app.
    private var handled = Set<Notification.Name>()
    private var settlesAt = Date.distantPast

    /// Nil when the app is already in front, where it can stay.
    init?(bundleID: String) {
        front = NSWorkspace.shared.frontmostApplication
        guard front?.bundleIdentifier != bundleID else { return nil }
        self.bundleID = bundleID
        hides = !Self.hasWindowOnScreen(bundleID: bundleID)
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
        guard hides || name == NSWorkspace.didActivateApplicationNotification, handled.insert(name).inserted else { return }
        settlesAt = Date().addingTimeInterval(0.6)
        // The app can show itself twice in a row, and hiding it passes the focus on a moment
        // later, not always to the right app. So this checks again.
        for delay in [0, 0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [front, hides] in
                if hides, !app.isHidden { app.hide() }
                if front == .current {
                    if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
                } else if app.isActive {
                    front?.activate()
                }
            }
        }
    }

    private static func hasWindowOnScreen(bundleID: String) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
              // The window list can still include a hidden app's windows.
              !app.isHidden,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return windows.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0
        }
    }
}
