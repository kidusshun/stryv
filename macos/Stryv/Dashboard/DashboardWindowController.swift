import AppKit
import SwiftUI
import StryvCore

enum DashboardPage: String, CaseIterable, Identifiable {
    case today
    case uncategorized
    case categories
    case rules
    case iphone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Calendar"
        case .uncategorized: "Uncategorized"
        case .categories: "Categories"
        case .rules: "Rules"
        case .iphone: "iPhone"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "calendar"
        case .uncategorized: "tray"
        case .categories: "square.stack.3d.up"
        case .rules: "list.bullet.rectangle"
        case .iphone: "iphone"
        }
    }
}

/// Whether the calendar shows one day or the week around it.
enum CalendarScope: String, CaseIterable, Identifiable {
    case day
    case week

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        }
    }
}

/// What the dashboard shows. Lives with the window controller so the menu bar can steer it.
@MainActor
final class DashboardNavigation: ObservableObject {
    @Published var page: DashboardPage = .today
    /// The day shown, and in week scope, a day in the week shown.
    @Published var date = Calendar.current.startOfDay(for: Date())
    @Published var calendarScope: CalendarScope = .day
    /// The devices the calendar counts, once iPhone activity is in Stryv.
    @Published var deviceFilter: ActivityDeviceFilter = .all
    /// The category the week chart shows on its own, open in the week's report.
    @Published var weekCategoryID: String?
    /// The app or website the week chart shows on its own. Within `weekCategoryID` when set.
    @Published var weekItemID: ActivityUsageID?
    @Published var isComposingIntent = false
    /// The app or website opened from the day's report, shown in place of the timeline.
    @Published var usageDetail: ActivityUsageID?
    /// The timeline block whose visits are listed beside the timeline, in place of the report.
    @Published var selectedBlockID: String?
    /// Whether the daily report ranks categories or apps and websites.
    @Published var reportMode: DailyReportMode = .categories
    /// "Change category" for a visit, page, app or website, shown as a sheet.
    @Published var categoryChange: CategoryChangeRequest?
    #if DEBUG
    /// Snapshots show hover-only row actions and open the first group of visits.
    @Published var revealsRowActions = false
    #endif
}

/// Hands back to the system the memory the dashboard has freed. Loading a day or a week makes
/// and drops many short-lived values; without this, their pages stay counted as Stryv's.
@MainActor
enum MemoryRelief {
    private static var pending: DispatchWorkItem?

    /// Once things settle: repeated calls within the delay run it once.
    static func soon(after delay: TimeInterval = 1.5) {
        pending?.cancel()
        let work = DispatchWorkItem {
            pending = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// Owns the dashboard window. The window and its SwiftUI tree exist only while open: closing
/// tears both down, so nothing draws or queries the tracker in the background. Tracking itself
/// keeps running in the app.
@MainActor
final class DashboardWindowController: NSObject, NSWindowDelegate {
    private let tracking: TrackingModel
    private let navigation = DashboardNavigation()
    private var window: NSWindow?
    /// Called after the window closes, for example to quit a demo run.
    var onClose: (() -> Void)?

    init(tracking: TrackingModel) {
        self.tracking = tracking
        super.init()
    }

    var isOpen: Bool { window != nil }

    func show(page: DashboardPage? = nil, composeIntent: Bool = false) {
        if let page { navigation.page = page }
        if composeIntent {
            navigation.page = .today
            navigation.isComposingIntent = true
        }
        let window = window ?? makeWindow()
        self.window = window
        tracking.changes.isVisible = true
        // While the dashboard is open Stryv acts like a normal app: Dock icon, app switcher.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        tracking.refreshPermission()
        tracking.phone.sync()
    }

    func close() {
        window?.performClose(nil)
    }

    private func makeWindow() -> NSWindow {
        let root = DashboardRootView()
            .environmentObject(tracking)
            .environmentObject(tracking.phone)
            .environmentObject(navigation)
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
        let hosting = NSHostingView(rootView: root)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Stryv"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Dash.nsCanvas
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 960, height: 620)
        window.contentView = hosting
        window.delegate = self
        window.setFrameAutosaveName("StryvDashboard")
        if !window.setFrameUsingName("StryvDashboard") { window.center() }
        window.tabbingMode = .disallowed
        return window
    }

    /// Covered, minimized or on another Space, the dashboard doesn't follow new activity.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        tracking.changes.isVisible = window.occlusionState.contains(.visible)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        // Drop the SwiftUI tree now so its tasks are cancelled and nothing keeps rendering.
        closing.contentView = nil
        closing.delegate = nil
        window = nil
        tracking.changes.isVisible = false
        navigation.isComposingIntent = false
        navigation.usageDetail = nil
        navigation.categoryChange = nil
        navigation.selectedBlockID = nil
        NSApp.setActivationPolicy(.accessory)
        onClose?()
        MemoryRelief.soon()
    }

    #if DEBUG
    private struct Shot {
        let name: String
        let prepare: () -> Void
        var delay: Double = 1.2
    }

    /// Renders the open dashboard to PNGs for QA: <path>-today.png, the report's Apps & Sites
    /// view as <path>-today-apps.png, the longest timeline block's visits as <path>-today-block.png,
    /// <path>-categories.png, <path>-rules.png, then the day's top app, its busiest website and
    /// its busiest browser as <path>-app.png, <path>-website.png and <path>-browser.png. Uses whatever data the
    /// tracker has (fixtures in demo mode). With STRYV_DASHBOARD_SNAPSHOT_SET=corrections it
    /// instead captures "Change category": its entry points and each scope of the sheet, as
    /// <path>-change-*.png, with the sheet drawn over the window. The default set also covers
    /// the week (see `weekShots`); STRYV_DASHBOARD_SNAPSHOT_SET=week captures only those.
    func saveSnapshots(to path: String, completion: @escaping () -> Void = {}) {
        let base = URL(fileURLWithPath: path).deletingPathExtension().path
        let set = ProcessInfo.processInfo.environment["STRYV_DASHBOARD_SNAPSHOT_SET"]
        Task { @MainActor [weak self] in
            guard let self else { return completion() }
            let day = try? await self.tracking.day(for: self.navigation.date)
            let week = try? await self.tracking.week(containing: self.navigation.date)
            let shots: [Shot]
            switch set {
            case "corrections": shots = self.correctionShots(day)
            case "week": shots = self.weekShots(week)
            default: shots = self.pageShots(day, week: week)
            }
            self.capture(shots, index: 0, base: base, completion: completion)
        }
    }

    /// The week in each mode: <path>-week.png (categories), -week-apps.png, -week-category.png
    /// (its top category open, the chart showing it alone), -week-category-item.png (an app or
    /// site inside it), -week-item.png (the top app or site across the week), -week-previous.png,
    /// then -week-item-day.png: that app or site opened on its busiest day, as a day.
    private func weekShots(_ week: ActivityWeek?) -> [Shot] {
        let navigation = self.navigation
        let today = Calendar.current.startOfDay(for: Date())
        func shot(
            _ name: String, mode: DailyReportMode = .categories, category: String? = nil,
            item: ActivityUsageID? = nil, date: Date = today
        ) -> Shot {
            Shot(name: name) {
                navigation.page = .today
                navigation.usageDetail = nil
                navigation.selectedBlockID = nil
                navigation.calendarScope = .week
                navigation.date = date
                navigation.reportMode = mode
                navigation.weekCategoryID = category
                navigation.weekItemID = item
            }
        }
        var shots = [shot("week"), shot("week-apps", mode: .appsAndSites)]
        guard let week else { return shots }
        if let top = week.usage.activeTotals.first?.category.id {
            shots.append(shot("week-category", category: top))
            if let inside = week.usage.topItems(in: top, limit: 1).first {
                shots.append(shot("week-category-item", category: top, item: inside.id))
            }
        }
        let item = week.usage.combined.first
        if let item {
            shots.append(shot("week-item", mode: .appsAndSites, item: item.id))
        }
        if let previous = Calendar.current.date(byAdding: .weekOfYear, value: -1, to: today) {
            shots.append(shot("week-previous", date: previous))
        }
        if let item {
            // The day with the most of it, opened as the week's day drill-down does.
            let busiest = week.days.max { left, right in
                Self.seconds(of: item, on: left.date) < Self.seconds(of: item, on: right.date)
            }
            if let busiest {
                shots.append(Shot(name: "week-item-day") {
                    navigation.calendarScope = .day
                    navigation.weekItemID = nil
                    navigation.date = busiest.date
                    DispatchQueue.main.async { navigation.usageDetail = item.id }
                })
            }
        }
        return shots
    }

    private static func seconds(of item: ActivityUsage, on date: Date) -> TimeInterval {
        guard let day = Calendar.current.dateInterval(of: .day, for: date) else { return 0 }
        return item.sessions.reduce(0) { total, session in
            let start = max(session.startedAt, day.start)
            let end = min(session.endedAt, day.end)
            return end > start ? total + end.timeIntervalSince(start) : total
        }
    }

    private func pageShots(_ day: ActivityDay?, week: ActivityWeek?) -> [Shot] {
        let navigation = self.navigation
        let today = Calendar.current.startOfDay(for: Date())
        func page(
            _ name: String, _ page: DashboardPage, _ detail: ActivityUsageID? = nil,
            mode: DailyReportMode = .categories, block: String? = nil, devices: ActivityDeviceFilter = .all
        ) -> Shot {
            Shot(name: name) {
                navigation.page = page
                navigation.deviceFilter = devices
                navigation.calendarScope = .day
                navigation.date = today
                navigation.weekCategoryID = nil
                navigation.weekItemID = nil
                navigation.usageDetail = detail
                navigation.reportMode = mode
                navigation.selectedBlockID = block
            }
        }
        var shots = [
            page("today", .today), page("today-apps", .today, mode: .appsAndSites),
            page("today-mac", .today, devices: .mac), page("today-iphone", .today, mode: .appsAndSites, devices: .phone),
        ]
        if let day {
            let longest = DayLayout(day: day).blocks.max { $0.trackedSeconds < $1.trackedSeconds }
            if let longest { shots.append(page("today-block", .today, block: longest.id)) }
        }
        shots += weekShots(week)
        shots += [
            page("uncategorized", .uncategorized), page("categories", .categories), page("rules", .rules),
            page("iphone", .iphone),
        ]
        if let day {
            let usage = ActivityUsageDay(sessions: day.sessions)
            let browser = usage.apps
                .filter { $0.sessions.contains { $0.domain != nil } }
                .max { Set($0.sessions.compactMap(\.domain)).count < Set($1.sessions.compactMap(\.domain)).count }
            let details: [(String, ActivityUsage?)] = [
                ("app", usage.apps.first),
                ("website", usage.websites.max { $0.sessions.count < $1.sessions.count }),
                ("browser", browser),
            ]
            for (name, item) in details {
                if let item { shots.append(page(name, .today, item.id)) }
            }
        }
        return shots
    }

    /// The timeline's visit list, a website's visits with their actions showing, then the
    /// sheet for one visit in each scope and for a whole browser.
    private func correctionShots(_ day: ActivityDay?) -> [Shot] {
        guard let day else { return [] }
        let navigation = self.navigation
        let layout = DayLayout(day: day)
        let titled = day.sessions.filter { !$0.isBreak && $0.domain != nil && $0.windowTitle != nil }
        guard let visit = titled.first(where: { $0.category.id != "learning" }) ?? titled.first,
              let website = visit.domain.flatMap(DomainRules.normalize) else { return [] }
        let block = layout.blocks.first { $0.sessions.contains { $0.id == visit.id } }
        let browser = layout.usage.apps.first { $0.sessions.contains { $0.id == visit.id } }
        let threeDaysAgo = Calendar.current.date(byAdding: .day, value: -2, to: layout.dayStart)

        func sheet(_ name: String, _ request: CategoryChangeRequest?) -> Shot {
            Shot(name: name, prepare: {
                navigation.page = .today
                navigation.usageDetail = .website(website)
                navigation.categoryChange = nil
                guard let request else { return }
                // Let the previous sheet finish closing before presenting the next.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { navigation.categoryChange = request }
            }, delay: 2.0)
        }
        func request(_ scope: CategoryChangeRequest.Scope, categoryID: String? = "learning") -> CategoryChangeRequest? {
            guard var request = CategoryChangeRequest.visit(
                visit, isOngoing: visit.id == layout.ongoingSessionID, day: layout.dayStart
            ) else { return nil }
            request.scope = scope
            request.categoryID = categoryID
            if scope == .past { request.rangeStart = threeDaysAgo }
            return request
        }

        var shots = [
            Shot(name: "change-timeline") {
                navigation.page = .today
                navigation.usageDetail = nil
                navigation.revealsRowActions = false
                // The block's visits take the report's place beside the timeline.
                navigation.selectedBlockID = block?.id
            },
            Shot(name: "change-usage") {
                navigation.selectedBlockID = nil
                navigation.revealsRowActions = true
                navigation.usageDetail = .website(website)
            },
            sheet("change-visit", request(.visit)),
            sheet("change-rule", request(.rule)),
            sheet("change-past", request(.past)),
        ]
        if let browser {
            var whole = CategoryChangeRequest.usage(browser, day: layout.dayStart)
            whole.scope = .rule
            shots.append(sheet("change-browser", whole))
        }
        shots.append(Shot(name: "", prepare: {
            navigation.categoryChange = nil
            navigation.revealsRowActions = false
        }, delay: 0.4))
        return shots
    }

    private func capture(_ shots: [Shot], index: Int, base: String, completion: @escaping () -> Void) {
        guard index < shots.count else {
            navigation.page = .today
            navigation.calendarScope = .day
            navigation.date = Calendar.current.startOfDay(for: Date())
            navigation.weekCategoryID = nil
            navigation.weekItemID = nil
            navigation.usageDetail = nil
            navigation.categoryChange = nil
            navigation.selectedBlockID = nil
            navigation.reportMode = .categories
            completion()
            return
        }
        shots[index].prepare()
        DispatchQueue.main.asyncAfter(deadline: .now() + shots[index].delay) { [weak self] in
            guard let self, let window = self.window, let image = Self.render(window) else {
                completion()
                return
            }
            if !shots[index].name.isEmpty {
                let output = "\(base)-\(shots[index].name).png"
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
            }
            self.capture(shots, index: index + 1, base: base, completion: completion)
        }
    }

    /// The window with its attached sheet, if any, drawn where it sits on screen.
    private static func render(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let main = snapshot(window) else { return nil }
        guard let sheetWindow = window.attachedSheet, let sheet = snapshot(sheetWindow) else { return main }
        let size = window.frame.size
        guard let output = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: main.pixelsWide, pixelsHigh: main.pixelsHigh,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return main }
        // Points, so drawing below lands at the window's backing scale.
        output.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: output) else { return main }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        main.draw(in: NSRect(origin: .zero, size: size))
        let frame = NSRect(
            x: sheetWindow.frame.minX - window.frame.minX, y: sheetWindow.frame.minY - window.frame.minY,
            width: sheetWindow.frame.width, height: sheetWindow.frame.height
        )
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.set()
        sheet.draw(in: frame)
        NSGraphicsContext.restoreGraphicsState()
        return output
    }

    private static func snapshot(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let view = window.contentView?.superview,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
    #endif
}

/// Lets views outside the dashboard (the menu bar popover) open it.
struct DashboardActions {
    var open: (DashboardPage?) -> Void = { _ in }
    var composeIntent: () -> Void = {}
}

private struct DashboardActionsKey: EnvironmentKey {
    static let defaultValue = DashboardActions()
}

extension EnvironmentValues {
    var dashboardActions: DashboardActions {
        get { self[DashboardActionsKey.self] }
        set { self[DashboardActionsKey.self] = newValue }
    }
}
