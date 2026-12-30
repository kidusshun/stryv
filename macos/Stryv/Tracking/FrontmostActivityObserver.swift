import AppKit
import ApplicationServices
import StryvCore

/// Watches only the foreground app and its focused window. Browser lookup never walks page content.
@MainActor
final class FrontmostActivityObserver {
    private static let appNotifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification]
    private static let windowNotifications = [kAXTitleChangedNotification, kAXUIElementDestroyedNotification]

    var onChange: ((ActivityIdentity?, Date) -> Void)?
    private(set) var isBrowserExcluded = false

    private var app: NSRunningApplication?
    private var appElement: AXUIElement?
    private var window: AXUIElement?
    private var observer: AXObserver?
    private var addressField: AXUIElement?
    private var observesAddress = false
    private var pendingCapture: Task<Void, Never>?
    private var browserRefresh: Task<Void, Never>?
    private var ardiaCapture: Task<Void, Never>?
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
        isBrowserExcluded = false
    }

    private func attachToFrontmostApp() {
        let observedAt = Date()
        detach()
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            publish(nil, at: observedAt)
            return
        }
        self.app = app
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.10)
        appElement = element
        var createdObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, context in
            guard let context else { return }
            let watcher = Unmanaged<FrontmostActivityObserver>.fromOpaque(context).takeUnretainedValue()
            let name = notification as String
            MainActor.assumeIsolated {
                if FrontmostActivityObserver.appNotifications.contains(name) || name == kAXUIElementDestroyedNotification {
                    watcher.capture(at: Date())
                } else {
                    watcher.scheduleCapture()
                }
            }
        }
        if AXObserverCreate(app.processIdentifier, callback, &createdObserver) == .success,
           let createdObserver {
            observer = createdObserver
            for name in Self.appNotifications { observe(name, on: element) }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(createdObserver), .commonModes)
        }
        capture(at: observedAt)
    }

    private func detach() {
        pendingCapture?.cancel()
        pendingCapture = nil
        browserRefresh?.cancel()
        browserRefresh = nil
        ardiaCapture?.cancel()
        ardiaCapture = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        window = nil
        addressField = nil
        observesAddress = false
        appElement = nil
        app = nil
    }

    @discardableResult
    private func observe(_ name: String, on element: AXUIElement) -> Bool {
        guard let observer else { return false }
        let result = AXObserverAddNotification(observer, element, name as CFString, Unmanaged.passUnretained(self).toOpaque())
        return result == .success || result == .notificationAlreadyRegistered
    }

    private func unobserve(_ names: [String], on element: AXUIElement?) {
        guard let observer, let element else { return }
        for name in names { AXObserverRemoveNotification(observer, element, name as CFString) }
    }

    private func scheduleCapture() {
        guard pendingCapture == nil else { return }
        let observedAt = Date()
        pendingCapture = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            self?.capture(at: observedAt)
        }
    }

    private func refreshBrowser(after delay: Duration) {
        guard browserRefresh == nil else { return }
        browserRefresh = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self else { return }
            self.browserRefresh = nil
            if self.pendingCapture == nil { self.capture(at: Date(), retry: false) }
        }
    }

    private func capture(at observedAt: Date, retry: Bool = true) {
        pendingCapture?.cancel()
        pendingCapture = nil
        browserRefresh?.cancel()
        browserRefresh = nil
        ardiaCapture?.cancel()
        ardiaCapture = nil
        guard let app, let appElement else { return }
        let currentWindow = AX.element(appElement, kAXFocusedWindowAttribute)
        if window != currentWindow {
            unobserve(Self.windowNotifications, on: window)
            unobserve([kAXValueChangedNotification], on: addressField)
            addressField = nil
            observesAddress = false
            window = currentWindow
            if let currentWindow {
                for name in Self.windowNotifications { observe(name, on: currentWindow) }
            }
        }
        let bundleID = app.bundleIdentifier ?? ""
        if ArdiaBrowser.isArdia(bundleID) {
            captureArdia(app, window: currentWindow, at: observedAt, retry: retry)
            return
        }
        // Desktop apps such as T3 Code can register HTTP(S) links for an embedded viewer.
        let isBrowser = ActivityBrowser.isBrowser(bundleIdentifier: bundleID)
        if isBrowser {
            // The browser must pass this check before we inspect its address or publish a visit.
            let mode = window.map { BrowserWindowPrivacy.mode(of: $0, in: appElement, bundleID: bundleID) } ?? .unknown
            guard mode == .regular else {
                unobserve([kAXValueChangedNotification], on: addressField)
                addressField = nil
                observesAddress = false
                publish(nil, at: observedAt, excludingBrowser: true)
                // A browser can expose its window before its accessibility state is ready.
                // Recover even if it emits no other notification when that state stabilizes.
                if mode == .unknown {
                    refreshBrowser(after: retry ? .milliseconds(250) : .seconds(2))
                }
                return
            }
        }
        let title = window.flatMap { AX.string($0, kAXTitleAttribute) }
        let host = isBrowser ? window.flatMap(browserHost) : nil
        if isBrowser,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier
            || AX.element(appElement, kAXFocusedWindowAttribute) != currentWindow {
            publish(nil, at: observedAt, excludingBrowser: true)
            scheduleCapture()
            return
        }
        let identity = ActivityIdentity(
            appName: app.localizedName ?? app.executableURL?.lastPathComponent ?? "Unknown app",
            bundleIdentifier: bundleID,
            windowTitle: title.flatMap { $0.isEmpty ? nil : String($0.prefix(512)) },
            domain: host
        )
        publish(identity, at: isBrowserExcluded ? Date() : observedAt)
        // With a hidden address bar, a navigation can change the domain without changing the title.
        if isBrowser, !observesAddress || host == nil {
            refreshBrowser(after: .seconds(2))
        }
    }

    /// Ardia answers a moment later, so the visit is recorded from `observedAt` once it has.
    private func captureArdia(_ app: NSRunningApplication, window: AXUIElement?, at observedAt: Date, retry: Bool) {
        ardiaCapture = Task { [weak self] in
            let front = await ArdiaBrowser.frontWindow(readsIncognito: false)
            guard !Task.isCancelled, let self, let appElement = self.appElement else { return }
            self.ardiaCapture = nil
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  AX.element(appElement, kAXFocusedWindowAttribute) == window else {
                self.publish(nil, at: observedAt, excludingBrowser: true)
                self.scheduleCapture()
                return
            }
            let title = window.flatMap { AX.string($0, kAXTitleAttribute) }
            guard let front, front.isRegular(title: title) else {
                self.publish(nil, at: observedAt, excludingBrowser: true)
                self.refreshBrowser(after: retry ? .milliseconds(250) : .seconds(2))
                return
            }
            // The title and the page change separately, so let them settle before recording.
            if retry, !front.matches(title: title) {
                self.refreshBrowser(after: .milliseconds(250))
                return
            }
            let identity = ActivityIdentity(
                appName: app.localizedName ?? "Ardia",
                bundleIdentifier: ArdiaWindow.bundleIdentifier,
                windowTitle: title.flatMap { $0.isEmpty ? nil : String($0.prefix(512)) },
                domain: front.host(title: title)
            )
            self.publish(identity, at: self.isBrowserExcluded ? Date() : observedAt)
            // Nothing announces a navigation that keeps the title.
            self.refreshBrowser(after: .seconds(2))
        }
    }

    private func publish(_ identity: ActivityIdentity?, at time: Date, excludingBrowser: Bool = false) {
        isBrowserExcluded = excludingBrowser
        onChange?(identity, time)
    }

    private func browserHost(of window: AXUIElement) -> String? {
        // Observe the address control as well as the title so same-title navigations can be seen.
        // Prefer the browser's document URL when available, and never store paths or address text.
        let documentHost = AX.urlString(window, kAXDocumentAttribute).flatMap(Self.host)
        if let addressField {
            if AX.element(addressField, kAXWindowAttribute) == window {
                if let documentHost { return documentHost }
                if AX.bool(addressField, kAXFocusedAttribute) == false,
                   let addressHost = AX.string(addressField, kAXValueAttribute).flatMap(Self.host) {
                    return addressHost
                }
            } else {
                unobserve([kAXValueChangedNotification], on: addressField)
                self.addressField = nil
                observesAddress = false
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
            switch role {
            case "AXWebArea":
                webHost = webHost ?? AX.urlString(element, kAXURLAttribute).flatMap(Self.host)
                continue
            case kAXMenuRole, kAXMenuBarRole, kAXMenuItemRole, kAXTabGroupRole:
                continue
            case kAXTextFieldRole, kAXComboBoxRole:
                if BrowserWindowPrivacy.isAddressField(element, role: role) {
                    if addressField != element {
                        unobserve([kAXValueChangedNotification], on: addressField)
                        addressField = element
                        observesAddress = observe(kAXValueChangedNotification, on: element)
                    }
                    if AX.bool(element, kAXFocusedAttribute) == false {
                        addressHost = AX.string(element, kAXValueAttribute).flatMap(Self.host)
                    }
                    if documentHost != nil || webHost != nil || addressHost != nil { break }
                }
                continue
            default:
                break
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
