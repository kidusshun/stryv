import AppKit
import ApplicationServices
import StryvCore

/// Watches only the foreground app and its focused window. Browser lookup never walks page content.
@MainActor
final class FrontmostActivityObserver {
    private static let appNotifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification]
    private static let windowNotifications = [kAXTitleChangedNotification, kAXUIElementDestroyedNotification]

    var onChange: ((ActivityIdentity?) -> Void)?

    private var app: NSRunningApplication?
    private var appElement: AXUIElement?
    private var window: AXUIElement?
    private var observer: AXObserver?
    private var addressField: AXUIElement?
    private var pendingCapture: Task<Void, Never>?
    private var activation: NSObjectProtocol?

    func start() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.attachToFrontmostApp() }
        }
        attachToFrontmostApp()
    }

    func stop() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        detach()
    }

    private func attachToFrontmostApp() {
        detach()
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            onChange?(nil)
            return
        }
        self.app = app
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.10)
        appElement = element
        var createdObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let watcher = Unmanaged<FrontmostActivityObserver>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.scheduleCapture() }
        }
        if AXObserverCreate(app.processIdentifier, callback, &createdObserver) == .success,
           let createdObserver {
            observer = createdObserver
            for name in Self.appNotifications { observe(name, on: element) }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(createdObserver), .commonModes)
        }
        capture()
    }

    private func detach() {
        pendingCapture?.cancel()
        pendingCapture = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        window = nil
        addressField = nil
        appElement = nil
        app = nil
    }

    private func observe(_ name: String, on element: AXUIElement) {
        guard let observer else { return }
        AXObserverAddNotification(observer, element, name as CFString, Unmanaged.passUnretained(self).toOpaque())
    }

    private func unobserve(_ names: [String], on element: AXUIElement?) {
        guard let observer, let element else { return }
        for name in names { AXObserverRemoveNotification(observer, element, name as CFString) }
    }

    private func scheduleCapture() {
        pendingCapture?.cancel()
        pendingCapture = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            self?.capture()
        }
    }

    private func capture() {
        guard let app, let appElement else { return }
        let currentWindow = AX.element(appElement, kAXFocusedWindowAttribute)
        if window != currentWindow {
            unobserve(Self.windowNotifications, on: window)
            unobserve([kAXValueChangedNotification], on: addressField)
            addressField = nil
            window = currentWindow
            if let currentWindow {
                for name in Self.windowNotifications { observe(name, on: currentWindow) }
            }
        }
        let bundleID = app.bundleIdentifier ?? ""
        let title = window.flatMap { AX.string($0, kAXTitleAttribute) }
        let host = window.flatMap { candidate in
            BrowserWatcher.browserBundleIdentifiers.contains(bundleID) ? browserHost(of: candidate) : nil
        }
        let identity = ActivityIdentity(
            appName: app.localizedName ?? app.executableURL?.lastPathComponent ?? "Unknown app",
            bundleIdentifier: bundleID,
            windowTitle: title.flatMap { $0.isEmpty ? nil : String($0.prefix(512)) },
            domain: host
        )
        onChange?(identity)
    }

    private func browserHost(of window: AXUIElement) -> String? {
        // Observe the address control as well as the title so same-title navigations can be seen.
        // Prefer the browser's document URL when available, and never store paths or address text.
        let documentHost = AX.urlString(window, kAXDocumentAttribute).flatMap(Self.host)
        if let addressField {
            if let documentHost { return documentHost }
            if AX.bool(addressField, kAXFocusedAttribute) != true,
               let addressHost = AX.string(addressField, kAXValueAttribute).flatMap(Self.host) {
                return addressHost
            }
        }
        var queue = [(element: window, depth: 0)]
        var next = 0
        var webHost: String?
        var addressHost: String?
        // Even a malformed/unresponsive AX tree has a strict work budget.
        let deadline = DispatchTime.now() + .milliseconds(60)
        while next < queue.count, next < 100, DispatchTime.now() < deadline {
            let (element, depth) = queue[next]
            next += 1
            guard let role = AX.string(element, kAXRoleAttribute) else { continue }
            if role == "AXWebArea" {
                webHost = webHost ?? AX.urlString(element, kAXURLAttribute).flatMap(Self.host)
                continue
            }
            if role == kAXTextFieldRole || role == kAXComboBoxRole {
                let identifiers = [
                    AX.string(element, kAXIdentifierAttribute),
                    AX.string(element, kAXDescriptionAttribute),
                    AX.string(element, kAXTitleAttribute),
                ].compactMap { $0 }.joined(separator: " ").lowercased()
                if identifiers.contains("address") || identifiers.contains("urlbar") || identifiers.contains("omnibox") {
                    if addressField != element {
                        unobserve([kAXValueChangedNotification], on: addressField)
                        addressField = element
                        observe(kAXValueChangedNotification, on: element)
                    }
                    if AX.bool(element, kAXFocusedAttribute) != true {
                        addressHost = AX.string(element, kAXValueAttribute).flatMap(Self.host)
                    }
                    if documentHost != nil || webHost != nil || addressHost != nil { break }
                }
                continue
            }
            if depth < 10, queue.count < 100 {
                let children = AX.elements(element, kAXChildrenAttribute)
                queue.append(contentsOf: children.prefix(100 - queue.count).map { ($0, depth + 1) })
            }
        }
        return documentHost ?? webHost ?? addressHost
            ?? AX.urlString(window, kAXURLAttribute).flatMap(Self.host)
    }

    private static func host(from value: String) -> String? {
        if let scheme = URLComponents(string: value)?.scheme?.lowercased(),
           scheme != "http", scheme != "https" { return nil }
        return DomainRules.host(inAddress: value).flatMap(DomainRules.normalize)
    }
}
