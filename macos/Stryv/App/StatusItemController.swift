import AppKit
import Combine
import SwiftUI

/// The menu bar icon and its popover. Left click opens the popover; right click opens a short
/// menu. The popover's content, and the focus music player with it, is created the first time
/// the popover opens and then kept, so music keeps playing after the popover closes.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: BlockModel
    private let overlay: BlockedOverlayController
    private let tracking: TrackingModel
    private let dashboard: DashboardWindowController
    /// Created on first popover show. It loads the YouTube player, so it waits until needed.
    private var player: FocusPlayer?
    private var cancellables: Set<AnyCancellable> = []
    private var outsideClickMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(model: BlockModel, overlay: BlockedOverlayController, tracking: TrackingModel, dashboard: DashboardWindowController) {
        self.model = model
        self.overlay = overlay
        self.tracking = tracking
        self.dashboard = dashboard
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }

        model.$status.combineLatest(model.$now)
            .sink { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateButton() }
            }
            .store(in: &cancellables)
        updateButton()

        #if DEBUG
        installDebugAids()
        #endif
    }

    private func makeContent(player: FocusPlayer) -> AnyView {
        let actions = DashboardActions(
            open: { [weak self] page in self?.openDashboard(page: page) },
            composeIntent: { [weak self] in self?.openDashboard(page: .today, composeIntent: true) }
        )
        return AnyView(
            MenuContentView()
                .environmentObject(model)
                .environmentObject(player)
                .environmentObject(overlay)
                .environmentObject(tracking)
                .environment(\.dashboardActions, actions)
        )
    }

    /// Builds the popover's content and the music player on first use.
    private func installContentIfNeeded() {
        guard player == nil else { return }
        let player = FocusPlayer()
        self.player = player
        // Spotify takes the focus for a moment when it starts, which mustn't close the popover.
        player.onSpotifyTakingFocus = { [weak self] isTaking in
            self?.popover.behavior = isTaking ? .applicationDefined : .transient
        }
        let hosting = NSHostingController(rootView: makeContent(player: player))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            popover.isShown ? closePopover() : showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        installContentIfNeeded()
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        setPopoverDisplayed(true)
        popover.contentViewController?.view.window?.makeKey()
        overlay.syncWithBlock()
        Task { await model.refresh() }

        // A menu bar app is often not the active app, so .transient alone doesn't see clicks
        // in other apps. Close on any click outside Stryv, and whenever Stryv loses focus.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePopover() }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.popover.behavior == .transient else { return }
                self.closePopover()
            }
        }
    }

    /// Per-second updates (the block countdown, the music position) only while the
    /// popover shows them. The menu bar shows whole minutes.
    private func setPopoverDisplayed(_ displayed: Bool) {
        model.showsSeconds = displayed
        player?.isDisplayed = displayed
    }

    private func closePopover() {
        if popover.isShown { popover.performClose(nil) }
        removeCloseTriggers()
    }

    func popoverDidClose(_ notification: Notification) {
        setPopoverDisplayed(false)
        removeCloseTriggers()
    }

    private func removeCloseTriggers() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    private func openDashboard(page: DashboardPage?, composeIntent: Bool = false) {
        closePopover()
        dashboard.show(page: page, composeIntent: composeIntent)
    }

    // MARK: - Right-click menu

    private func showMenu() {
        closePopover()
        let menu = NSMenu()
        menu.addItem(item("Open Dashboard", symbol: "calendar") { [weak self] in self?.openDashboard(page: .today) })
        if tracking.activeIntent != nil {
            menu.addItem(item("End Intent Session", symbol: "stop.circle") { [weak self] in
                Task { try? await self?.tracking.stopIntent() }
            })
        } else {
            menu.addItem(item("Start Intent Session…", symbol: "scope") { [weak self] in
                self?.openDashboard(page: .today, composeIntent: true)
            })
        }
        menu.addItem(item("Categories and Rules…", symbol: "gearshape") { [weak self] in self?.openDashboard(page: .categories) })
        menu.addItem(.separator())
        menu.addItem(item("Quit Stryv", symbol: nil) { NSApp.terminate(nil) })
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func item(_ title: String, symbol: String?, action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, action: action)
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    private func updateButton() {
        guard let button = statusItem.button else { return }
        if let block = model.activeBlock {
            let image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Stryv: blocking")
            image?.isTemplate = true
            button.image = image
            button.title = " " + Format.menuBarRemaining(block.remaining(at: model.now))
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        } else {
            let image = NSImage(systemSymbolName: "shield.lefthalf.filled", accessibilityDescription: "Stryv")
            image?.isTemplate = true
            button.image = image
            button.title = ""
        }
    }

    #if DEBUG
    /// STRYV_SHOW_POPOVER=1 opens the popover on launch. STRYV_SNAPSHOT_PATH=/x.png also
    /// renders the popover content to PNGs (x-light.png and x-dark.png).
    private func installDebugAids() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["STRYV_SHOW_POPOVER"] != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.showPopover()
            guard let path = environment["STRYV_SNAPSHOT_PATH"] else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                self?.saveSnapshot(to: path, appearance: .aqua, suffix: "light")
                self?.saveSnapshot(to: path, appearance: .darkAqua, suffix: "dark")
            }
        }
    }

    private func saveSnapshot(to path: String, appearance: NSAppearance.Name, suffix: String) {
        guard let player else { return }
        let hostingView = NSHostingView(rootView: makeContent(player: player))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 380, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        // Draw on the popover's material so the snapshot matches the real translucent popover.
        let material = NSVisualEffectView()
        material.material = .popover
        material.blendingMode = .withinWindow
        material.state = .active
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: material.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: material.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: material.bottomAnchor),
        ])
        window.contentView = material
        hostingView.layoutSubtreeIfNeeded()
        window.setContentSize(hostingView.fittingSize)
        window.orderFrontRegardless()
        hostingView.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let contentView = window.contentView?.superview,
                  let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else { return }
            contentView.cacheDisplay(in: contentView.bounds, to: rep)
            let url = URL(fileURLWithPath: path)
            let output = url.deletingPathExtension().path + "-\(suffix).png"
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
            window.orderOut(nil)
        }
    }
    #endif
}

/// An NSMenuItem that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func run() {
        handler()
    }
}
