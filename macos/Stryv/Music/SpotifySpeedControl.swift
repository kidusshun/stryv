import AppKit
import StryvCore

/// Reads and changes Spotify's playback speed by pressing the speed button in its window, with
/// Accessibility. Spotify's Apple events don't cover speed. It works while Spotify is hidden or
/// behind other windows, and Spotify only has the button for podcasts and audiobooks.
final class SpotifySpeedControl: @unchecked Sendable {
    enum Failure: Error {
        /// Stryv doesn't have Accessibility access.
        case notAllowed
        /// Spotify was opened without `launchArguments`, so its controls can't be reached.
        case needsRestart
        /// Spotify runs without a window, as after opening in the background.
        case noWindow
        /// Spotify doesn't show its speed button.
        case unavailable
    }

    /// The first makes Spotify describe its window's controls to Accessibility. It has no other
    /// way to turn that on, and ignores requests for it while running. The second keeps its menus
    /// opening while the window is covered or off screen.
    static let launchArguments = ["--force-renderer-accessibility", "--disable-backgrounding-occluded-windows"]

    /// Reading Spotify's window takes a third of a second, so it's done off the main thread.
    private let queue = DispatchQueue(label: "com.stryv.mac.spotify-speed", qos: .userInitiated)
    /// The last button found. Only used on `queue`.
    private var button: AXUIElement?

    func speed() async throws -> Double {
        try await perform { try self.findButton().speed }
    }

    /// Returns the speed Spotify shows afterwards.
    func set(_ speed: Double) async throws -> Double {
        try await perform {
            guard AX.isTrusted else { throw Failure.notAllowed }
            let (app, window) = try Self.window()
            // A hidden app's menus never open, and its labels go stale. So Spotify is shown for a
            // moment, off screen.
            let origin = app.isHidden ? AX.frame(of: window)?.origin : nil
            if origin != nil {
                app.unhide()
                for _ in 0..<20 where app.isHidden { Thread.sleep(forTimeInterval: 0.02) }
                Self.move(window, to: Self.offScreen)
            }
            defer {
                if let origin {
                    app.hide()
                    for _ in 0..<20 where !app.isHidden { Thread.sleep(forTimeInterval: 0.02) }
                    Self.move(window, to: origin)
                }
            }
            let current = try self.findButton()
            if origin == nil, current.speed == speed { return speed }
            // The button closes the menu if it's open already.
            var choice = Self.search(window, role: kAXMenuItemRole) { $0 == speed }.found?.element
            if choice == nil { AXUIElementPerformAction(current.element, kAXPressAction as CFString) }
            for _ in 0..<8 where choice == nil {
                Thread.sleep(forTimeInterval: 0.15)
                choice = Self.search(window, role: kAXMenuItemRole) { $0 == speed }.found?.element
            }
            guard let choice else {
                // Closes the menu again.
                AXUIElementPerformAction(current.element, kAXPressAction as CFString)
                throw Failure.unavailable
            }
            AXUIElementPerformAction(choice, kAXPressAction as CFString)
            for _ in 0..<10 {
                Thread.sleep(forTimeInterval: 0.1)
                if let shown = try? self.findButton().speed, shown == speed { return shown }
            }
            return try self.findButton().speed
        }
    }

    private func perform<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private func findButton() throws -> (element: AXUIElement, speed: Double) {
        guard AX.isTrusted else { throw Failure.notAllowed }
        if let button, let speed = Self.speed(of: button) { return (button, speed) }
        button = nil
        let result = Self.search(try Self.window().window, role: kAXButtonRole) { _ in true }
        guard let found = result.found else {
            // Without the argument there's only the window's frame, and nothing of the page in it.
            throw result.hasPage ? Failure.unavailable : Failure.needsRestart
        }
        button = found.element
        return found
    }

    private static func window() throws -> (app: NSRunningApplication, window: AXUIElement) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyApp.bundleID).first(where: { !$0.isTerminated }) else {
            throw Failure.noWindow
        }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1)
        guard let window = AX.elements(element, kAXWindowsAttribute).first else { throw Failure.noWindow }
        return (app, window)
    }

    /// Past the bottom right corner of every display.
    private static var offScreen: CGPoint {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &displays, &count)
        let all = displays.prefix(Int(count)).map(CGDisplayBounds).reduce(CGRect.null) { $0.union($1) }
        return CGPoint(x: all.maxX - 1, y: all.maxY - 1)
    }

    private static func move(_ window: AXUIElement, to point: CGPoint) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private static func speed(of element: AXUIElement) -> Double? {
        [kAXDescriptionAttribute, kAXTitleAttribute].lazy
            .compactMap { AX.string(element, $0) }
            .compactMap(SpotifySpeed.parse).first
    }

    private static func search(
        _ window: AXUIElement, role: String, matching: (Double) -> Bool
    ) -> (found: (element: AXUIElement, speed: Double)?, hasPage: Bool) {
        var elements = [window]
        var next = 0
        var hasPage = false
        let deadline = Date().addingTimeInterval(4)
        while next < elements.count, next < 20_000, Date() < deadline {
            let element = elements[next]
            next += 1
            let elementRole = AX.string(element, kAXRoleAttribute)
            if elementRole == "AXWebArea" { hasPage = true }
            if elementRole == role, let speed = speed(of: element), matching(speed) { return ((element, speed), true) }
            elements += AX.elements(element, kAXChildrenAttribute)
        }
        return (nil, hasPage)
    }
}
