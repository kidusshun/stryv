import SwiftUI

@main
struct StryvApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Stryv lives in the menu bar (see StatusItemController). The dashboard is an AppKit
        // window that exists only while open (see DashboardWindowController).
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.showDashboard(page: .categories) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("Open Dashboard") { appDelegate.showDashboard(page: .today) }
                    .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var blockModel: BlockModel?
    private var overlay: BlockedOverlayController?
    private var statusItem: StatusItemController?
    private var tracking: TrackingModel?
    private var dashboard: DashboardWindowController?
    private var intentNotifier: IntentNotifier?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["STRYV_DASHBOARD_DEMO"] == "1" {
            launchDashboardDemo()
            return
        }
        #endif

        // Tracking starts once with the app and keeps running while the dashboard is closed.
        let tracking = TrackingModel()
        tracking.start()
        let blockModel = BlockModel()
        let dashboard = DashboardWindowController(tracking: tracking, lockInSites: { blockModel.blocklist })
        let intentNotifier = IntentNotifier(tracking: tracking)
        intentNotifier.onOpen = { [weak dashboard] in dashboard?.show(page: .today) }
        self.intentNotifier = intentNotifier

        let overlay = BlockedOverlayController(model: blockModel)
        overlay.onBlockedPagesChange = { [weak tracking] in tracking?.updateBlockedPages($0) }
        statusItem = StatusItemController(model: blockModel, overlay: overlay, tracking: tracking, dashboard: dashboard)
        self.blockModel = blockModel
        self.overlay = overlay
        self.tracking = tracking
        self.dashboard = dashboard

        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["STRYV_OVERLAY_SNAPSHOT"] {
            overlay.saveDebugSnapshot(to: path)
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        tracking?.stop()
    }

    /// Clicking the Dock icon while the dashboard is minimized or behind other windows.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        dashboard?.show()
        return false
    }

    func showDashboard(page: DashboardPage? = nil) {
        dashboard?.show(page: page)
    }

    #if DEBUG
    /// STRYV_DASHBOARD_DEMO=1 opens the dashboard on fixture data, with no blocker, overlay,
    /// music or menu bar item. STRYV_DASHBOARD_PAGE=today|categories|rules picks the page.
    /// STRYV_DASHBOARD_SNAPSHOT=/path/shot.png writes shot-today.png, shot-categories.png and
    /// shot-rules.png, then quits.
    private func launchDashboardDemo() {
        let environment = ProcessInfo.processInfo.environment
        let tracking = TrackingModel(reviewMode: true)
        tracking.start()
        let dashboard = DashboardWindowController(tracking: tracking, lockInSites: { BlockModel.defaultBlocklist })
        dashboard.onClose = { NSApp.terminate(nil) }
        self.tracking = tracking
        self.dashboard = dashboard

        let page = environment["STRYV_DASHBOARD_PAGE"].flatMap(DashboardPage.init(rawValue:)) ?? .today
        dashboard.show(page: page)

        if let path = environment["STRYV_DASHBOARD_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                dashboard.saveSnapshots(to: path) {
                    NSApp.terminate(nil)
                }
            }
        }
    }
    #endif
}
