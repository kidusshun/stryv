import AppKit
import ApplicationServices
import StryvCore

struct BlockedPageMatch: Equatable {
    struct Sidebar: Equatable {
        var strip: CGRect
        var revealEdge: CGRect
    }

    var domain: String
    var processIdentifier: pid_t
    var bundleIdentifier: String
    /// Where to cover, in Cocoa screen coordinates (bottom-left origin).
    var frame: CGRect
    /// The browser window's number, so the cover can sit just above it.
    var windowNumber: Int
    var sidebar: Sidebar?
}

/// Notices when a browser tab on a blocked site is on screen, without a browser extension.
/// It reads the browser's own window through macOS Accessibility:
///
/// - follows the browser you used last, so its window stays covered while another app is
///   in front, until you hide it, minimize it or switch to another Space;
/// - re-checks when macOS reports a change: another app comes to the front, or the
///   browser's focused window, title, position or size changes;
/// - reads the page URL, the address bar and the window title, and matches them against the
///   blocked domains. Ardia is asked for its page instead (see `ArdiaBrowser`).
@MainActor
final class BrowserWatcher {
    nonisolated static let browserBundleIdentifiers = ActivityBrowser.bundleIdentifiers

    private static let appNotifications = [
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXTitleChangedNotification,
    ]
    private static let windowNotifications = [
        kAXTitleChangedNotification,
        kAXMovedNotification,
        kAXResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXUIElementDestroyedNotification,
    ]

    var onChange: ((BlockedPageMatch?) -> Void)?

    private var domains: [String] = []
    private var isRunning = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var observer: AXObserver?
    private var observedPid: pid_t?
    private var observedApp: AXUIElement?
    private var observedWindow: AXUIElement?
    private var pendingCheck: DispatchWorkItem?
    private var compactSidebar: AXUIElement?
    /// The website last read from Ardia, and the window it was in.
    private var ardiaPage: (window: AXUIElement, host: String?)?
    private var ardiaLookup: Task<Void, Never>?

    func start(domains: [String]) {
        self.domains = domains
        guard !isRunning else {
            scheduleCheck()
            return
        }
        isRunning = true
        let center = NSWorkspace.shared.notificationCenter
        let recheck: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck() }
        }
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { self?.frontmostAppChanged(to: app) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated { self?.appTerminated(pid) }
            },
            center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: recheck),
            center.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main, using: recheck),
            center.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main, using: recheck),
        ]
        frontmostAppChanged()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
        detach()
        pendingCheck?.cancel()
        pendingCheck = nil
        onChange?(nil)
    }

    // MARK: - Observation

    /// Follows the browser that just came to the front. Another app coming to the front
    /// keeps the current browser, whose window may still show behind it.
    private func frontmostAppChanged(to activatedApp: NSRunningApplication? = nil) {
        if let app = activatedApp ?? NSWorkspace.shared.frontmostApplication,
           let bundleID = app.bundleIdentifier,
           Self.browserBundleIdentifiers.contains(bundleID) {
            if app.processIdentifier != observedPid {
                detach()
                attach(to: app.processIdentifier)
            }
        } else if observedPid == nil, let pid = Self.topmostBrowserOnScreen() {
            attach(to: pid)
        }
        // Use the new window order as soon as it is available. macOS can still reorder
        // windows after delivering the activation notification, so check once more.
        check()
        scheduleCheck()
    }

    private func appTerminated(_ pid: pid_t?) {
        guard let pid, pid == observedPid else { return }
        detach()
        if let next = Self.topmostBrowserOnScreen() { attach(to: next) }
        scheduleCheck()
    }

    /// The browser that owns the frontmost normal window on screen, if any.
    private static func topmostBrowserOnScreen() -> pid_t? {
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        for info in windows where (info[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  browserBundleIdentifiers.contains(bundleID)
            else { continue }
            return pid
        }
        return nil
    }

    /// The number of the browser's on-screen window at `frame` (Accessibility coordinates).
    /// Nil when it isn't on screen, for example on another Space.
    private static func onScreenWindowNumber(pid: pid_t, frame: CGRect) -> Int? {
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        for info in windows where (info[kCGWindowOwnerPID as String] as? pid_t) == pid && (info[kCGWindowLayer as String] as? Int) == 0 {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  abs(rect.minX - frame.minX) < 2, abs(rect.minY - frame.minY) < 2,
                  abs(rect.width - frame.width) < 2, abs(rect.height - frame.height) < 2,
                  let number = info[kCGWindowNumber as String] as? Int
            else { continue }
            return number
        }
        return nil
    }

    private func attach(to pid: pid_t) {
        var newObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, context in
            guard let context else { return }
            let watcher = Unmanaged<BrowserWatcher>.fromOpaque(context).takeUnretainedValue()
            let name = notification as String
            MainActor.assumeIsolated { watcher.axNotification(name) }
        }
        guard AXObserverCreate(pid, callback, &newObserver) == .success, let newObserver else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.appNotifications {
            AXObserverAddNotification(newObserver, appElement, name as CFString, context)
        }
        if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "app.zen-browser.zen" {
            AXObserverAddNotification(newObserver, appElement, kAXFocusedUIElementChangedNotification as CFString, context)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
        observer = newObserver
        observedPid = pid
        observedApp = appElement
        observeFocusedWindow()
    }

    private func observeFocusedWindow() {
        guard let observer, let observedApp else { return }
        if let observedWindow {
            for name in Self.windowNotifications {
                AXObserverRemoveNotification(observer, observedWindow, name as CFString)
            }
        }
        observedWindow = AX.element(observedApp, kAXFocusedWindowAttribute)
            ?? AX.element(observedApp, kAXMainWindowAttribute)
        if let observedWindow {
            let context = Unmanaged.passUnretained(self).toOpaque()
            for name in Self.windowNotifications {
                AXObserverAddNotification(observer, observedWindow, name as CFString, context)
            }
        }
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        observedPid = nil
        observedApp = nil
        observedWindow = nil
        compactSidebar = nil
        ardiaLookup?.cancel()
        ardiaLookup = nil
        ardiaPage = nil
    }

    private func axNotification(_ name: String) {
        if name == kAXFocusedWindowChangedNotification || name == kAXMainWindowChangedNotification
            || name == kAXUIElementDestroyedNotification {
            observeFocusedWindow()
        }
        scheduleCheck()
    }

    /// Coalesces bursts of notifications (a page load fires several) into one check.
    private func scheduleCheck() {
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.check() }
        }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    private func check() {
        guard isRunning else { return }
        compactSidebar = nil
        onChange?(currentMatch())
        lookUpArdiaPage()
    }

    /// Ardia's page is read with Apple events, so the match follows once it has answered.
    private func lookUpArdiaPage() {
        ardiaLookup?.cancel()
        ardiaLookup = nil
        guard let observedPid, let observedApp,
              ArdiaBrowser.isArdia(NSRunningApplication(processIdentifier: observedPid)?.bundleIdentifier) else { return }
        ardiaLookup = Task { [weak self] in
            // The title and the page change separately, so give them time to agree.
            for attempt in 0..<4 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
                let front = await ArdiaBrowser.frontWindow(readsIncognito: true)
                guard !Task.isCancelled, let self else { return }
                guard let window = AX.element(observedApp, kAXFocusedWindowAttribute) ?? self.observedWindow else { continue }
                let title = AX.string(window, kAXTitleAttribute)
                guard let front, front.matches(title: title) else { continue }
                self.ardiaPage = (window, front.host(title: title))
                self.onChange?(self.currentMatch())
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.ardiaPage = nil
            self.onChange?(self.currentMatch())
        }
    }

    /// Read just the sidebar when deciding if its cover can return after the pointer leaves.
    func sidebarOverlapsPage(_ strip: CGRect) -> Bool {
        guard let compactSidebar, let frame = AX.frame(of: compactSidebar) else { return false }
        return !AX.cocoaRect(fromAX: frame).intersection(strip).isEmpty
    }

    // MARK: - Reading the browser window

    private func currentMatch() -> BlockedPageMatch? {
        guard let pid = observedPid, let observedApp,
              let app = NSRunningApplication(processIdentifier: pid), !app.isHidden, !app.isTerminated,
              let bundleID = app.bundleIdentifier,
              let window = AX.element(observedApp, kAXFocusedWindowAttribute) ?? observedWindow,
              AX.bool(window, kAXMinimizedAttribute) != true,
              let windowFrame = AX.frame(of: window),
              let windowNumber = Self.onScreenWindowNumber(pid: pid, frame: windowFrame)
        else { return nil }

        let scan = WindowScan(window: window)
        let pageHost = ArdiaBrowser.isArdia(bundleID)
            ? ardiaPage.flatMap { $0.window == window ? $0.host : nil }
            : scan.currentHost()
        guard let host = pageHost,
              let domain = DomainRules.blockedDomain(for: host, in: domains)
        else { return nil }

        let chromeFrame = scan.chrome.flatMap(AX.frame)
        var sidebar: BlockedPageMatch.Sidebar?
        let cover: CGRect
        if bundleID == "app.zen-browser.zen", let page = scan.webAreaFrame, let chromeFrame,
           let layout = BlockedPageCover.compactSidebar(page: page, window: windowFrame, chrome: chromeFrame) {
            compactSidebar = scan.chrome
            cover = layout.main
            sidebar = .init(strip: AX.cocoaRect(fromAX: layout.strip), revealEdge: AX.cocoaRect(fromAX: layout.revealEdge))
        } else {
            guard let area = BlockedPageCover.area(page: scan.webAreaFrame, window: windowFrame, chrome: chromeFrame)
            else { return nil }
            cover = area
        }
        return BlockedPageMatch(
            domain: domain, processIdentifier: pid, bundleIdentifier: bundleID,
            frame: AX.cocoaRect(fromAX: cover), windowNumber: windowNumber, sidebar: sidebar
        )
    }
}

/// One pass over a browser window's accessibility tree (toolbar and tab strip only; it
/// never walks into page content).
private struct WindowScan {
    var title: String?
    var document: String?
    var webAreaURL: String?
    var webAreaFrame: CGRect?
    var addressValues: [String] = []
    /// The browser's own bar that holds the address field: a toolbar above the page, or
    /// Zen's sidebar, which slides over the page in compact mode.
    var chrome: AXUIElement?

    init(window: AXUIElement) {
        title = AX.string(window, kAXTitleAttribute)
        document = AX.string(window, kAXDocumentAttribute)

        // Every element visited and its parent's index, to find the bar around the address field.
        var elements: [AXUIElement] = []
        var parents: [Int?] = []
        var webAreaIndex: Int?
        var addressIndex: Int?
        var queue: [(element: AXUIElement, depth: Int, parent: Int?)] = [(window, 0, nil)]
        var largestWebArea: CGFloat = 0
        while elements.count < queue.count, elements.count < 600 {
            let (element, depth, parent) = queue[elements.count]
            let index = elements.count
            elements.append(element)
            parents.append(parent)
            let role = AX.string(element, kAXRoleAttribute)
            if role == "AXWebArea" {
                if let frame = AX.frame(of: element), frame.width * frame.height > largestWebArea {
                    largestWebArea = frame.width * frame.height
                    webAreaFrame = frame
                    webAreaURL = AX.urlString(element, kAXURLAttribute)
                    webAreaIndex = index
                }
                continue
            }
            if role == kAXTextFieldRole || role == kAXComboBoxRole {
                if addressIndex == nil { addressIndex = index }
                // Skip the address bar while you're typing in it.
                if AX.bool(element, kAXFocusedAttribute) != true, let value = AX.string(element, kAXValueAttribute) {
                    addressValues.append(value)
                }
                continue
            }
            if depth < 14 {
                for child in AX.elements(element, kAXChildrenAttribute) {
                    queue.append((child, depth + 1, index))
                }
            }
        }

        // The bar is the address field's outermost ancestor that doesn't also hold the page.
        if let webAreaIndex, let addressIndex {
            var pageBranch = Set<Int>()
            var cursor: Int? = webAreaIndex
            while let index = cursor {
                pageBranch.insert(index)
                cursor = parents[index]
            }
            var bar = addressIndex
            while let parent = parents[bar], !pageBranch.contains(parent) {
                bar = parent
            }
            chrome = elements[bar]
        }
    }

    /// The page's own URL is the most reliable signal. Error pages ("can't reach this site")
    /// often have no usable URL, so fall back to the window document, address bar and title.
    func currentHost() -> String? {
        if let webAreaURL, let host = DomainRules.host(inAddress: webAreaURL) { return host }
        for candidate in [document].compactMap({ $0 }) + addressValues + [title].compactMap({ $0 }) {
            if let host = DomainRules.host(inAddress: candidate) { return host }
        }
        return nil
    }
}

/// Small typed wrappers over the C Accessibility API.
enum AX {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func urlString(_ element: AXUIElement, _ attribute: String) -> String? {
        let raw = value(element, attribute)
        if let url = raw as? URL { return url.absoluteString }
        return raw as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        value(element, attribute) as? Bool
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = value(element, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        (value(element, attribute) as? [AXUIElement]) ?? []
    }

    /// Frame in Accessibility coordinates (top-left origin of the main display).
    static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = value(element, kAXPositionAttribute),
              let sizeValue = value(element, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }

    /// Converts a top-left-origin Accessibility rect into Cocoa's bottom-left-origin space.
    static func cocoaRect(fromAX rect: CGRect) -> CGRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}
