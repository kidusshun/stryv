import AppKit
import Combine
import SwiftUI
import StryvCore

@MainActor
final class BlockedOverlayState: ObservableObject {
    @Published var domain = ""
    @Published var endsAt = Date()
    @Published var quote = ""
}

/// Shows the native "this site is blocked" panel over the browser's page area while a block
/// is active, and wires the browser watcher to the block and the Accessibility permission.
@MainActor
final class BlockedOverlayController: ObservableObject {
    private let model: BlockModel
    private let watcher = BrowserWatcher()
    private let state = BlockedOverlayState()
    /// Created the first time a blocked page is shown.
    private var existingPanel: NSPanel?
    private var sidebarPanel: NSPanel?
    private var globalPointerMonitor: Any?
    private var localPointerMonitor: Any?
    private var sidebarRestore: DispatchWorkItem?
    private var isSidebarRevealed = false
    private var cancellables: Set<AnyCancellable> = []
    private var trustObserver: NSObjectProtocol?
    private var currentMatch: BlockedPageMatch?
    private var quotes = QuoteDeck.focus
    private var quoteTimer: Timer?
    /// How long each quote stays up while the blocked screen is showing.
    private static let quoteInterval: TimeInterval = 20

    @Published private(set) var isAccessibilityTrusted = AX.isTrusted

    /// Called when the blocked sites, or the browser being covered, change.
    var onBlockedPagesChange: ((BlockedPages) -> Void)?
    private var blockedPages = BlockedPages() {
        didSet { if blockedPages != oldValue { onBlockedPagesChange?(blockedPages) } }
    }

    init(model: BlockModel) {
        self.model = model
        watcher.onChange = { [weak self] match in self?.show(match) }

        model.$status
            .map { $0?.block }
            .removeDuplicates()
            .sink { [weak self] _ in
                // Let the @Published value land before reading the model.
                DispatchQueue.main.async { self?.syncWithBlock() }
            }
            .store(in: &cancellables)

        // macOS broadcasts this whenever any app's Accessibility permission changes.
        trustObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { self?.syncWithBlock() }
            }
        }
    }

    func requestAccessibility() {
        AX.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func syncWithBlock() {
        isAccessibilityTrusted = AX.isTrusted
        if let block = model.status?.block, block.isActive(at: Date()), isAccessibilityTrusted {
            state.endsAt = block.endsAt
            blockedPages.domains = block.domains
            watcher.start(domains: block.domains)
        } else {
            watcher.stop()
            show(nil)
            blockedPages.domains = []
        }
    }

    private func show(_ match: BlockedPageMatch?) {
        let previous = currentMatch
        currentMatch = match
        blockedPages.coveredBrowser = match?.bundleIdentifier
        guard let match else {
            existingPanel?.orderOut(nil)
            hideSidebarPanel()
            stopQuoteRotation()
            return
        }
        // A fresh quote every time the screen appears or moves to another blocked site.
        if previous?.domain != match.domain {
            state.quote = quotes.next()
            startQuoteRotation()
            state.domain = match.domain
        }
        if previous?.windowNumber != match.windowNumber {
            existingPanel?.orderOut(nil)
            hideSidebarPanel()
        }
        let panel = existingPanel ?? makePanel()
        existingPanel = panel
        if panel.frame != match.frame { panel.setFrame(match.frame, display: true) }
        // Use the same level when the browser gains or loses focus, so other apps can
        // cover it normally. AX and workspace changes can reorder even an unchanged match.
        showSidebarPanel(for: match, previous: previous?.sidebar)
        panel.order(.above, relativeTo: match.windowNumber)
    }

    private func showSidebarPanel(for match: BlockedPageMatch, previous: BlockedPageMatch.Sidebar?) {
        guard let sidebar = match.sidebar else {
            hideSidebarPanel()
            return
        }
        let panel = sidebarPanel ?? makeSidebarPanel()
        sidebarPanel = panel
        if panel.frame != sidebar.strip { panel.setFrame(sidebar.strip, display: true) }
        let sidebarIsOpen = watcher.sidebarOverlapsPage(sidebar.strip)
        if !panel.isVisible || sidebar != previous {
            sidebarRestore?.cancel()
            sidebarRestore = nil
            isSidebarRevealed = sidebarIsOpen
            panel.alphaValue = sidebarIsOpen ? 0 : 1
        } else if sidebarIsOpen {
            setSidebarRevealed(true)
        }
        panel.order(.above, relativeTo: match.windowNumber)
        updatePointerMonitoring()
        pointerMoved()
    }

    private func updatePointerMonitoring() {
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]
        if globalPointerMonitor == nil {
            globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved(event) }
            }
        }
        if localPointerMonitor == nil {
            localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved(event) }
                return event
            }
        }
    }

    private func hideSidebarPanel() {
        sidebarRestore?.cancel()
        sidebarRestore = nil
        sidebarPanel?.orderOut(nil)
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        globalPointerMonitor = nil
        localPointerMonitor = nil
    }

    private func pointerMoved(_ event: NSEvent? = nil) {
        guard let match = currentMatch, let sidebar = match.sidebar else { return }
        let point = event?.cgEvent.map { AX.cocoaRect(fromAX: CGRect(origin: $0.location, size: .zero)).origin }
            ?? NSEvent.mouseLocation
        let isBrowserActive = NSWorkspace.shared.frontmostApplication?.processIdentifier == match.processIdentifier
        let isOverOpenSidebar = isSidebarRevealed && sidebar.strip.contains(point)
        if isBrowserActive && (sidebar.revealEdge.contains(point) || isOverOpenSidebar) {
            sidebarRestore?.cancel()
            sidebarRestore = nil
            // The strip is click-through even before it disappears. Zen owns the hover
            // and can slide its sidebar underneath without moving the main cover.
            setSidebarRevealed(true)
        } else {
            guard isSidebarRevealed, sidebarRestore == nil else { return }
            restoreSidebarCover(after: .milliseconds(250), retries: 3)
        }
    }

    /// Zen may keep its sidebar open briefly after the pointer leaves, for example while
    /// a menu closes. Give that animation time and read the sidebar alone a few times.
    private func restoreSidebarCover(after delay: DispatchTimeInterval, retries: Int) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let sidebar = self.currentMatch?.sidebar else { return }
                self.sidebarRestore = nil
                if self.watcher.sidebarOverlapsPage(sidebar.strip) {
                    if retries > 0 { self.restoreSidebarCover(after: .milliseconds(200), retries: retries - 1) }
                } else {
                    self.setSidebarRevealed(false)
                }
            }
        }
        sidebarRestore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func setSidebarRevealed(_ revealed: Bool) {
        guard revealed != isSidebarRevealed, let panel = sidebarPanel else { return }
        isSidebarRevealed = revealed
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.10
            panel.animator().alphaValue = revealed ? 0 : 1
        }
    }

    /// Shuffles to the next quote every `quoteInterval` seconds, only while the screen is up.
    private func startQuoteRotation() {
        quoteTimer?.invalidate()
        let timer = Timer(timeInterval: Self.quoteInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                withAnimation(.easeInOut(duration: 0.6)) { self.state.quote = self.quotes.next() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        quoteTimer = timer
    }

    private func stopQuoteRotation() {
        quoteTimer?.invalidate()
        quoteTimer = nil
    }

    private func closeTab() {
        guard let match = currentMatch else { return }
        // ⌘W in the browser, which closes the current tab.
        let source = CGEventSource(stateID: .hidSystemState)
        let keyW: CGKeyCode = 13
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyW, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.postToPid(match.processIdentifier)
        }
    }

    #if DEBUG
    /// Renders the blocked screen to a PNG (STRYV_OVERLAY_SNAPSHOT=/path.png).
    func saveDebugSnapshot(to path: String) {
        let sample = BlockedOverlayState()
        sample.domain = "youtube.com"
        sample.endsAt = Date().addingTimeInterval(47 * 60 + 12)
        sample.quote = QuoteDeck.focus.quotes[0]
        let hostingView = NSHostingView(rootView: BlockedOverlayView(state: sample) {})
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1100, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        window.backgroundColor = NSColor(calibratedRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)
        window.contentView = hostingView
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let view = window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            window.orderOut(nil)
        }
    }
    #endif

    private func makePanel() -> NSPanel {
        let panel = makeCoverPanel()
        panel.acceptsMouseMovedEvents = true
        let view = BlockedOverlayView(state: state) { [weak self] in self?.closeTab() }
        let hostingView = NSHostingView(rootView: view)
        // The panel's size comes from the browser window, never from the SwiftUI content.
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        return panel
    }

    private func makeSidebarPanel() -> NSPanel {
        let panel = makeCoverPanel()
        panel.ignoresMouseEvents = true
        panel.setAccessibilityElement(false)
        let hostingView = NSHostingView(rootView: BlockedOverlayBackdrop())
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        return panel
    }

    private func makeCoverPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .normal
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }
}
