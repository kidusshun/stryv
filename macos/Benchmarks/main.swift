import AppKit
import SQLite3
import StryvCore
import SwiftUI

// Runs one scenario of Stryv's real code against a copy of an activity database, and prints
// what it cost as one line of JSON. `Scripts/benchmark.sh` builds this against a checkout and
// runs every scenario in its own process. It never touches the real database: the script
// points HOME at a temporary folder.

private struct Usage {
    var wall = DispatchTime.now().uptimeNanoseconds
    var cpu: UInt64 = 0
    var instructions: UInt64 = 0
    var written: UInt64 = 0
    var footprint: UInt64 = 0
    var peak: UInt64 = 0

    static func now() -> Usage {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = info.ri_user_time + info.ri_system_time
        return Usage(
            cpu: ticks * UInt64(timebase.numer) / UInt64(timebase.denom), instructions: info.ri_instructions,
            written: info.ri_diskio_byteswritten, footprint: info.ri_phys_footprint, peak: info.ri_lifetime_max_phys_footprint
        )
    }
}

private func report(_ values: [String: Double]) {
    let data = try! JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

/// The median cost of one run, after `warmup` runs that aren't counted.
@MainActor
private func measure(_ runs: Int, warmup: Int = 2, _ body: () async throws -> Void) async throws {
    var walls: [Double] = [], cpus: [Double] = [], instructions: [Double] = [], written: UInt64 = 0
    for run in 0..<(warmup + runs) {
        let before = Usage.now()
        try await body()
        let after = Usage.now()
        guard run >= warmup else { continue }
        walls.append(Double(after.wall - before.wall) / 1e6)
        cpus.append(Double(after.cpu - before.cpu) / 1e6)
        instructions.append(Double(after.instructions - before.instructions) / 1e6)
        written += after.written - before.written
    }
    let middle = runs / 2
    report([
        "wall_ms": walls.sorted()[middle], "cpu_ms": cpus.sorted()[middle], "minstr": instructions.sorted()[middle],
        "written_kb": Double(written) / Double(runs) / 1024, "peak_mb": Double(Usage.now().peak) / 1_048_576,
    ])
}

/// Tracks how long the main thread works, and when it last did.
@MainActor
private final class MainThreadMeter {
    private(set) var busy: UInt64 = 0
    private var lastWork = DispatchTime.now().uptimeNanoseconds
    /// When the work that followed `start` was done: the last before a tenth of a second of quiet.
    private(set) var answered = DispatchTime.now().uptimeNanoseconds
    private var isAnswered = false
    private var woke = DispatchTime.now().uptimeNanoseconds

    init() {
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, .max
        ) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                if activity == .afterWaiting {
                    self.woke = now
                } else {
                    let length = now - self.woke
                    self.busy += length
                    if length > 1_000_000 {
                        if self.woke > self.answered + 100_000_000 { self.isAnswered = true }
                        if !self.isAnswered { self.answered = now }
                        self.lastWork = now
                    }
                    self.woke = now
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func start() -> UInt64 {
        isAnswered = false
        answered = DispatchTime.now().uptimeNanoseconds
        return answered
    }

    /// Waits until nothing over 1 ms has run on the main thread for a while.
    func settle() async {
        lastWork = DispatchTime.now().uptimeNanoseconds
        let limit = lastWork + 3_000_000_000
        while DispatchTime.now().uptimeNanoseconds < min(limit, lastWork + 700_000_000) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// Shows the dashboard in an almost invisible window that never takes the focus.
@MainActor
private func openDashboard(_ tracking: TrackingModel, _ navigation: DashboardNavigation) -> NSWindow {
    let root = DashboardRootView()
        .environmentObject(tracking).environmentObject(tracking.phone).environmentObject(navigation)
        .environment(\.colorScheme, .dark).preferredColorScheme(.dark)
    let window = NSWindow(
        contentRect: NSRect(x: 80, y: 80, width: 1180, height: 780), styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.alphaValue = 0.01
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: root)
    window.orderFrontRegardless()
    return window
}

@MainActor
private func dashboard(
    _ tracking: TrackingModel, prepare: (DashboardNavigation) -> Void, repeats: Int = 0, action: ((Int, DashboardNavigation) async throws -> Void)? = nil
) async throws {
    let meter = MainThreadMeter()
    let navigation = DashboardNavigation()
    prepare(navigation)
    try await Task.sleep(for: .milliseconds(500))
    var before = Usage.now(), busy = meter.busy
    var start = meter.start()
    let window = openDashboard(tracking, navigation)
    await meter.settle()
    var spent = Double(meter.answered - start) / 1e6
    if let action {
        before = Usage.now(); busy = meter.busy; spent = 0
        for index in 0..<repeats {
            start = meter.start()
            try await action(index, navigation)
            await meter.settle()
            spent += Double(meter.answered - start) / 1e6
        }
    }
    let after = Usage.now()
    let count = Double(max(1, repeats))
    try await Task.sleep(for: .seconds(2))
    let settled = Usage.now()
    report([
        "wall_ms": spent / count, "cpu_ms": Double(after.cpu - before.cpu) / 1e6 / count,
        "main_ms": Double(meter.busy - busy) / 1e6 / count, "minstr": Double(after.instructions - before.instructions) / 1e6 / count,
        "footprint_mb": Double(settled.footprint) / 1_048_576, "peak_mb": Double(settled.peak) / 1_048_576,
    ])
    window.close()
}

@MainActor
private func run(_ scenario: String) async throws {
    let environment = ProcessInfo.processInfo.environment
    let database = URL(fileURLWithPath: environment["STRYV_BENCH_DB"]!)
    let day = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: Double(environment["STRYV_BENCH_DAY"]!)!))

    func model() -> TrackingModel {
        let tracking = TrackingModel()
        tracking.start()
        return tracking
    }

    switch scenario {
    case "launch":
        try await measure(10) {
            let store = try ActivityStore(url: database)
            _ = try store.load()
        }
    case "day":
        let tracking = model()
        try await measure(25) { _ = DayLayout(day: try await tracking.day(for: day)) }
    case "old-day":
        let tracking = model()
        let old = Calendar.current.date(byAdding: .day, value: -14, to: day)!
        try await measure(25) { _ = DayLayout(day: try await tracking.day(for: old)) }
    case "week":
        let tracking = model()
        try await measure(15) { _ = try await tracking.week(containing: day) }
    case "review-dot":
        let tracking = model()
        try await measure(25) { _ = try await tracking.hasUncategorizedActivity() }
    case "review-list":
        let tracking = model()
        try await measure(15) { _ = try await tracking.uncategorizedItems() }
    case "category-preview":
        let tracking = model()
        let first = Calendar.current.date(byAdding: .day, value: -120, to: day)!
        try await measure(10) {
            _ = try await tracking.previewCategoryChanges(field: .domain, pattern: "github.com", categoryID: "learning", from: first, through: day)
        }
    case "classify":
        // Every visit of the day, as tracking classifies them one at a time.
        let tracking = model()
        let identities = try await tracking.day(for: day).sessions.map(\.identity)
        let rules = tracking.rules
        try await measure(15) {
            for identity in identities {
                _ = ActivityClassifier.categoryID(for: identity, at: day, rules: rules, intent: nil, browsingCategoryID: "browsing")
            }
        }
    case "save-visits":
        // 100 visits saved one at a time, as they end.
        let store = try ActivityStore(url: database)
        _ = try store.load()
        var next = 0
        try await measure(8) {
            for _ in 0..<100 {
                next += 1
                let start = day.addingTimeInterval(Double(next))
                store.append(ActivityRecord(
                    id: UUID().uuidString, startedAt: start, endedAt: start.addingTimeInterval(1),
                    identity: ActivityIdentity(appName: "Bench", bundleIdentifier: "bench", windowTitle: "A window title of a usual length"),
                    categoryID: "work"
                )) { error in fatalError("\(error)") }
                store.flush()
            }
        }
    case "open-day":
        try await dashboard(model(), prepare: { $0.date = day })
    case "open-week":
        try await dashboard(model(), prepare: { $0.date = day; $0.calendarScope = .week })
    case "reopen-day", "reopen-week":
        // As when the app has been running: the frameworks are warm, the window is new.
        let tracking = model()
        let navigation = DashboardNavigation()
        navigation.date = day
        navigation.calendarScope = scenario == "reopen-week" ? .week : .day
        let meter = MainThreadMeter()
        openDashboard(tracking, navigation).close()
        await meter.settle()
        var walls: [Double] = []
        var before = Usage.now()
        for index in 0..<7 {
            if index == 1 { before = Usage.now(); walls = [] }
            let start = meter.start()
            let window = openDashboard(tracking, navigation)
            await meter.settle()
            walls.append(Double(meter.answered - start) / 1e6)
            window.contentView = nil
            window.close()
            await meter.settle()
        }
        let after = Usage.now()
        report([
            "wall_ms": walls.sorted()[walls.count / 2], "cpu_ms": Double(after.cpu - before.cpu) / 6e6,
            "minstr": Double(after.instructions - before.instructions) / 6e6, "footprint_mb": Double(after.footprint) / 1_048_576,
        ])
    case "covered":
        let tracking = model()
        let sessions = try await tracking.day(for: day).sessions.filter { !$0.isBreak }
        let visit = sessions[sessions.count / 2]
        #if HAS_ACTIVITY_CHANGES
        let hide = { tracking.changes.isVisible = false }
        #else
        let hide = {}
        #endif
        try await dashboard(tracking, prepare: { $0.date = day }, repeats: 10) { index, _ in
            hide()
            try await tracking.moveVisit(id: visit.recordID, categoryID: index.isMultiple(of: 2) ? "learning" : "work")
        }
    case "intent":
        let tracking = model()
        try await tracking.startIntent(name: "Focus", categoryID: "work", duration: 3600)
        try await dashboard(tracking, prepare: { $0.date = day }, repeats: 1) { _, _ in
            try await Task.sleep(for: .seconds(10))
        }
    case "refresh-day":
        // Another app's window changed while the dashboard stays open: a visit ends and is saved.
        let tracking = model()
        let sessions = try await tracking.day(for: day).sessions.filter { !$0.isBreak }
        let visit = sessions[sessions.count / 2]
        try await dashboard(tracking, prepare: { $0.date = day }, repeats: 10) { index, _ in
            try await tracking.moveVisit(id: visit.recordID, categoryID: index.isMultiple(of: 2) ? "learning" : "work")
        }
    case "refresh-week":
        let tracking = model()
        let sessions = try await tracking.day(for: day).sessions.filter { !$0.isBreak }
        let visit = sessions[sessions.count / 2]
        try await dashboard(tracking, prepare: { $0.date = day; $0.calendarScope = .week }, repeats: 6) { index, _ in
            try await tracking.moveVisit(id: visit.recordID, categoryID: index.isMultiple(of: 2) ? "learning" : "work")
        }
    case "switch-days":
        try await dashboard(model(), prepare: { $0.date = day }, repeats: 6) { index, navigation in
            navigation.date = Calendar.current.date(byAdding: .day, value: -(index + 1), to: day)!
        }
    default:
        fatalError("Unknown scenario \(scenario)")
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
Task { @MainActor in
    do {
        try await run(CommandLine.arguments[1])
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}
application.run()
