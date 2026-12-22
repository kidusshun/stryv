import AppKit
import os
import StryvCore

/// Brings iPhone and iPad Screen Time into Stryv's activity history, while the user has it on.
///
/// Every few minutes, and when asked, it reads the Biome folders iCloud fills on this Mac. It
/// only re-reads a device when its files changed, then saves each closed app session with the
/// category the rules give it. Unknown apps get their names from the App Store, if allowed.
@MainActor
final class PhoneSync: ObservableObject {
    enum Status: Equatable {
        case off
        case checking
        case needsFullDiskAccess
        case notSharing
        case ready
        case failed(String)
    }

    @Published private(set) var isEnabled: Bool
    @Published private(set) var looksUpNames: Bool
    @Published private(set) var status: Status = .off
    @Published private(set) var devices: [SyncedDevice] = []
    @Published private(set) var summary = PhoneActivitySummary()
    @Published private(set) var lastChecked: Date?

    /// Gives the rules to classify new sessions with. Set by the tracking model.
    var classificationContext: () -> (rules: [ActivityRule], browsingCategoryID: String?) = { ([], nil) }
    /// Called after imported visits or names changed what the calendar shows.
    var onActivityChanged: () -> Void = {}
    /// Called once when the user turns syncing on, to add rules for common iPhone apps.
    var onFirstEnable: () -> Void = {}

    private static let enabledKey = "phoneScreenTimeEnabled"
    private static let lookupKey = "phoneScreenTimeLooksUpNames"
    private static let interval: TimeInterval = 5 * 60
    /// How long a lookup that found nothing waits before trying again.
    private nonisolated static let retryLookupAfter: TimeInterval = 14 * 24 * 60 * 60

    private let logger = Logger(subsystem: "com.stryv.mac", category: "phone-sync")
    private let source = PhoneScreenTimeSource()
    private let reviewMode: Bool
    private var store: ActivityStore?
    private var timer: Timer?
    private var running: Task<Void, Never>?
    private var lookups: Task<Void, Never>?
    private var pendingRun = false
    private var activationObserver: NSObjectProtocol?

    init(reviewMode: Bool) {
        self.reviewMode = reviewMode
        let defaults = UserDefaults.standard
        isEnabled = reviewMode || defaults.bool(forKey: Self.enabledKey)
        looksUpNames = defaults.object(forKey: Self.lookupKey) as? Bool ?? true
        if reviewMode {
            status = .ready
            devices = [SyncedDevice(id: ActivityDemo.phoneDeviceID, name: "Demo iPhone", signature: nil, importedAt: Date())]
            lastChecked = Date()
        }
    }

    func attach(_ store: ActivityStore) {
        self.store = store
        refreshSummary()
        // Coming back from System Settings after granting access shows the result at once.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.status == .needsFullDiskAccess || self.status == .notSharing else { return }
                self.sync()
            }
        }
        guard isEnabled else { return }
        startTimer()
        sync()
    }

    func detach() {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        timer?.invalidate()
        timer = nil
        running?.cancel()
        lookups?.cancel()
        running = nil
        lookups = nil
        store = nil
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled, !reviewMode else { return }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled {
            if !UserDefaults.standard.bool(forKey: "phoneScreenTimeAddedRules") {
                UserDefaults.standard.set(true, forKey: "phoneScreenTimeAddedRules")
                onFirstEnable()
            }
            startTimer()
            sync()
        } else {
            timer?.invalidate()
            timer = nil
            running?.cancel()
            lookups?.cancel()
            status = .off
        }
    }

    func setLooksUpNames(_ enabled: Bool) {
        guard enabled != looksUpNames else { return }
        looksUpNames = enabled
        UserDefaults.standard.set(enabled, forKey: Self.lookupKey)
        if enabled { sync() } else { lookups?.cancel() }
    }

    /// Opens Privacy & Security → Full Disk Access, where the user adds Stryv.
    func openFullDiskAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Turns syncing off and removes every imported visit.
    func deleteImportedActivity() throws {
        guard let store else { return }
        setEnabled(false)
        running = nil
        try store.deletePhoneActivity()
        refreshSummary()
        onActivityChanged()
    }

    /// Checks for new iPhone activity now. A check already running is followed by one more.
    func sync() {
        guard isEnabled, !reviewMode, let store else { return }
        guard running == nil else {
            pendingRun = true
            return
        }
        if status != .ready { status = .checking }
        let context = classificationContext()
        let source = source
        running = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.importNewActivity(from: source, into: store, rules: context.rules, browsingCategoryID: context.browsingCategoryID)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.finish(result)
        }
    }

    private func finish(_ result: ImportResult) {
        running = nil
        lastChecked = Date()
        switch result {
        case .access(.needsFullDiskAccess): status = .needsFullDiskAccess
        case .access(.notSharing): status = .notSharing
        case .access(.granted), .imported: status = .ready
        case .failed(let message): status = .failed(message)
        }
        if case .imported(let changed, let unnamed) = result {
            refreshSummary()
            if changed { onActivityChanged() }
            if looksUpNames, !unnamed.isEmpty { lookUpNames(unnamed) }
        }
        if pendingRun, isEnabled {
            pendingRun = false
            sync()
        }
    }

    private func refreshSummary() {
        guard let store else { return }
        summary = (try? store.phoneActivitySummary()) ?? PhoneActivitySummary()
        devices = (try? store.syncedDevices()) ?? []
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: Import

    private enum ImportResult: Sendable {
        case access(PhoneScreenTimeSource.Access)
        /// Whether any visit changed, and the bundle ids that only have a guessed name.
        case imported(changed: Bool, unnamed: [String])
        case failed(String)
    }

    private nonisolated static func importNewActivity(
        from source: PhoneScreenTimeSource, into store: ActivityStore,
        rules: [ActivityRule], browsingCategoryID: String?
    ) -> ImportResult {
        let access = source.access()
        guard access == .granted else { return .access(access) }
        do {
            let known = Dictionary(uniqueKeysWithValues: try store.syncedDevices().map { ($0.id, $0) })
            let names = try store.appNames()
            var changed = false
            var unnamed: Set<String> = []
            for device in source.devices() {
                let segments = source.segments(of: device)
                let signature = source.signature(of: segments)
                let previous = known[device.id]
                if let previous, previous.signature == signature, previous.name == device.name { continue }
                // Sessions from files already read are saved, so only new and changed files are read.
                let unread = PhoneAppFocus.filesToRead(segments.map(\.signature), since: previous?.signature)
                let intervals = source.intervals(in: Array(segments[unread]))
                var resolved: [String: String] = [:]
                let records = intervals.map { interval -> ActivityRecord in
                    let bundle = interval.bundleIdentifier
                    let name = resolved[bundle] ?? {
                        let (name, isGuess) = appName(for: bundle, stored: names[bundle])
                        if isGuess { unnamed.insert(bundle) }
                        resolved[bundle] = name
                        return name
                    }()
                    let identity = ActivityIdentity(appName: name, bundleIdentifier: bundle)
                    // Intent sessions describe work on the Mac, so they don't apply to the phone.
                    let categoryID = ActivityClassifier.categoryID(
                        for: identity, at: interval.start, rules: rules, intent: nil, browsingCategoryID: browsingCategoryID
                    )
                    return ActivityRecord(
                        id: "iphone:\(device.id):\(bundle):\(Int64((interval.start.timeIntervalSinceReferenceDate * 1000).rounded()))",
                        startedAt: interval.start, endedAt: interval.end, identity: identity,
                        categoryID: categoryID, deviceID: device.id
                    )
                }
                try store.importPhoneSessions(
                    records, device: SyncedDevice(id: device.id, name: device.name, signature: signature, importedAt: Date())
                )
                changed = changed || !records.isEmpty
            }
            let retry = Date().addingTimeInterval(-retryLookupAfter)
            let due = unnamed.filter { bundle in names[bundle].map { $0.name == nil && $0.lookedUpAt < retry } ?? true }
            return .imported(changed: changed, unnamed: due.sorted())
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// The best name without the network: the built-in table, a saved lookup, the same app
    /// installed on this Mac, then a guess from the bundle id.
    private nonisolated static func appName(for bundle: String, stored: StoredAppName?) -> (name: String, isGuess: Bool) {
        if PhoneApps.isKnown(bundle) { return (PhoneApps.name(for: bundle), false) }
        if let name = stored?.name { return (name, false) }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            let name = FileManager.default.displayName(atPath: url.path)
            return (name.hasSuffix(".app") ? String(name.dropLast(4)) : name, false)
        }
        return (PhoneApps.name(for: bundle), true)
    }

    // MARK: App Store names

    /// Asks the App Store's public lookup for apps known only by bundle id. Only the bundle id
    /// and the region are sent. At most a batch per check, one at a time.
    private func lookUpNames(_ bundles: [String]) {
        guard lookups == nil, let store else { return }
        let batch = Array(bundles.prefix(25))
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        lookups = Task { [weak self] in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 10
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            var renamed = false
            for bundle in batch {
                guard !Task.isCancelled else { break }
                guard let name = await Self.appStoreName(for: bundle, country: country, session: session) else { continue }
                do {
                    try store.saveAppName(name.isEmpty ? nil : name, for: bundle, at: Date())
                    renamed = renamed || !name.isEmpty
                } catch {
                    self?.logger.error("Couldn’t save an app name: \(String(reflecting: error), privacy: .private)")
                }
            }
            guard let self else { return }
            self.lookups = nil
            if renamed { self.onActivityChanged() }
        }
    }

    /// The app's name, an empty string when the App Store doesn't know it, or nil when the lookup failed.
    /// Not every region has a storefront the lookup can search (Ethiopia doesn't), so an empty
    /// answer from the user's region is asked again in the US store.
    private nonisolated static func appStoreName(for bundle: String, country: String, session: URLSession) async -> String? {
        let regional = await appStoreName(for: bundle, storefront: country, session: session)
        guard regional == "", country != "us" else { return regional }
        return await appStoreName(for: bundle, storefront: "us", session: session)
    }

    private nonisolated static func appStoreName(for bundle: String, storefront country: String, session: URLSession) async -> String? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [URLQueryItem(name: "bundleId", value: bundle), URLQueryItem(name: "country", value: country)]
        guard let url = components?.url else { return nil }
        struct Response: Decodable {
            struct App: Decodable { let trackName: String? }
            let results: [App]
        }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let name = try JSONDecoder().decode(Response.self, from: data).results.first?.trackName ?? ""
            return String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        } catch {
            return nil
        }
    }
}
