import AppKit
import Combine
import os
import StryvCore

@MainActor
final class TrackingModel: ObservableObject {
    @Published private(set) var status: TrackingStatus = .unavailable
    @Published private(set) var categories = ActivityDefaults.categories
    @Published private(set) var rules = ActivityDefaults.rules
    @Published private(set) var activeIntent: ActivityIntent?
    /// When the dashboard should read activity again.
    let changes = ActivityChanges()

    /// Called when an intent session reaches its end time, but not when the user ends it.
    var onIntentExpired: ((ActivityIntent) -> Void)?
    /// iPhone and iPad Screen Time, imported into the same history.
    let phone: PhoneSync

    private struct OpenSession {
        let id = UUID().uuidString
        let startedAt: Date
        let identity: ActivityIdentity
        var categoryID: String
        var hasManualCategory = false

        func ending(at date: Date) -> ActivityRecord? {
            guard date > startedAt else { return nil }
            return ActivityRecord(id: id, startedAt: startedAt, endedAt: date, identity: identity, categoryID: categoryID)
        }
    }

    private let reviewMode: Bool
    private let logger = Logger(subsystem: "com.stryv.mac", category: "activity")
    private let presence = ActivityPresenceObserver()
    private let foreground = FrontmostActivityObserver()
    private var preferences = ActivityPreferences()
    private var store: ActivityStore?
    private var openSession: OpenSession?
    /// What's in front, including a blocked page that isn't being recorded. Nil while away.
    private var foregroundActivity: ActivityIdentity?
    private var blockedPages = BlockedPages()
    private var demoCategoryIDs: [String: String] = [:]
    private var intentTimer: Timer?
    private var permissionObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var running = false
    private var writeFailed = false

    init(reviewMode: Bool = false) {
        self.reviewMode = reviewMode
        phone = PhoneSync(reviewMode: reviewMode)
    }

    func start() {
        guard !running else { return }
        running = true
        writeFailed = false
        if reviewMode {
            status = .demo
            return
        }

        do {
            let directory = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let url = directory.appendingPathComponent("Stryv/Tracking/activity.sqlite3")
            let store = try ActivityStore(url: url)
            preferences = try store.load()
            self.store = store
        } catch {
            logger.error("Activity store initialization failed: \(String(reflecting: error), privacy: .private)")
            return
        }

        categories = preferences.categories
        rules = preferences.rules
        if let intent = preferences.intent, intent.endsAt > Date() {
            activeIntent = intent
            scheduleIntentExpiry()
        } else {
            preferences.intent = nil
            activeIntent = nil
        }
        foreground.onChange = { [weak self] identity, time in self?.foregroundChanged(to: identity, at: time) }
        presence.onChange = { [weak self] state in self?.presenceChanged(state) }
        presence.start()
        watchPermissionChange(.init("com.apple.accessibility.api"), in: DistributedNotificationCenter.default())
        watchPermissionChange(NSApplication.didBecomeActiveNotification, in: .default)
        refreshPermission()
        phone.classificationContext = { [weak self] in
            (self?.rules ?? [], self?.preferences.browsingCategoryID)
        }
        phone.onActivityChanged = { [weak self] in self?.changes.edited() }
        phone.onFirstEnable = { [weak self] in self?.addPhoneStarterRules() }
        if let store { phone.attach(store) }
    }

    /// Adds rules for common iPhone apps after the user's own, so theirs keep precedence.
    private func addPhoneStarterRules() {
        var next = preferences
        let existing = Set(next.rules.map(\.id))
        let patterns = Set(next.rules.filter { $0.field == .bundleIdentifier }.map { $0.pattern.lowercased() })
        let added = PhoneApps.starterRules(categories: next.categories, browsingCategoryID: next.browsingCategoryID)
            .filter { !existing.contains($0.id) && !patterns.contains($0.pattern.lowercased()) }
        guard !added.isEmpty else { return }
        next.rules.append(contentsOf: added)
        do {
            try apply(next)
        } catch {
            logger.error("Couldn’t add iPhone rules: \(String(reflecting: error), privacy: .private)")
        }
    }

    func stop() {
        guard running else { return }
        running = false
        presence.stop()
        foreground.stop()
        foregroundActivity = nil
        transition(to: nil, at: Date())
        intentTimer?.invalidate()
        intentTimer = nil
        for (center, observer) in permissionObservers { center.removeObserver(observer) }
        permissionObservers.removeAll()
        phone.detach()
        store?.flush()
        store = nil
    }

    func refreshPermission() {
        guard running, !reviewMode else { return }
        let next: TrackingStatus
        if store == nil || writeFailed {
            next = .unavailable
        } else if preferences.paused {
            next = .paused
        } else {
            next = AX.isTrusted ? .recording : .needsAccessibility
        }
        if status != next { status = next }
        presence.setEnabled(next == .recording)
    }

    func openAccessibilitySettings() {
        guard !reviewMode, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func setPaused(_ paused: Bool) async throws {
        guard preferences.paused != paused else { return }
        var next = preferences
        next.paused = paused
        try apply(next)
        refreshPermission()
    }

    func day(for date: Date, devices: ActivityDeviceFilter = .all) async throws -> ActivityDay {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .day, for: date) else { throw TrackingError.invalidDate }
        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let (records, ongoingSessionID) = try await activityRecords(in: interval, asOf: Date())
        return await Self.offMain {
            let sessions = devices.sessions(records.compactMap { $0.session(in: interval, categories: byID) })
            return ActivityDay(
                date: interval.start, sessions: sessions,
                ongoingSessionID: sessions.contains { $0.id == ongoingSessionID } ? ongoingSessionID : nil
            )
        }
    }

    /// Works out what the dashboard shows away from the main thread, so the window stays smooth.
    nonisolated static func offMain<Value: Sendable>(_ work: @Sendable () -> Value) async -> Value { work() }

    func week(containing date: Date, devices: ActivityDeviceFilter = .all) async throws -> ActivityWeek {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: date) else { throw TrackingError.invalidDate }
        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let now = Date()
        let (records, _) = try await activityRecords(in: interval, asOf: now)
        try Task.checkCancellation()
        // The fixture shows a complete example day regardless of the current time.
        let asOf = reviewMode
            ? calendar.dateInterval(of: .day, for: now)?.end.addingTimeInterval(-1) ?? now
            : now
        return await Self.offMain {
            ActivityWeek(
                interval: interval, sessions: devices.sessions(records.compactMap { $0.session(in: interval, categories: byID) }),
                asOf: asOf, calendar: calendar
            )
        }
    }

    private func activityRecords(
        in interval: DateInterval, asOf now: Date
    ) async throws -> (records: [ActivityRecord], ongoingSessionID: String?) {
        if reviewMode { return (demoRecords(in: interval), nil) }
        guard let store else { throw TrackingError.unavailable }
        let current = openSession?.ending(at: now)
        var stored = try await store.records(in: interval)
        guard let current, current.startedAt < interval.end, current.endedAt > interval.start,
              !stored.contains(where: { $0.id == current.id }) else { return (stored, nil) }
        stored.append(current)
        let isOngoing = interval.contains(now) && openSession?.id == current.id
        return (stored, isOngoing ? current.id : nil)
    }

    func moveVisit(id: String, categoryID: String) async throws {
        try validateCorrectionCategory(categoryID)
        if let session = openSession, session.id == id {
            guard !session.identity.isBreak else { throw TrackingError.missingVisit }
            guard session.categoryID != categoryID else { return }
            openSession?.categoryID = categoryID
            openSession?.hasManualCategory = true
        } else if reviewMode {
            guard demoRecords().contains(where: { $0.id == id && !$0.identity.isBreak }) else {
                throw TrackingError.missingVisit
            }
            demoCategoryIDs[id] = categoryID
        } else {
            guard let store else { throw TrackingError.unavailable }
            try await store.updateCategories(
                [ActivityCategoryChange(id: id, previousCategoryID: nil)], to: categoryID
            )
        }
        changes.edited()
    }

    func hasUncategorizedActivity() async throws -> Bool {
        let knownCategories = Set(categories.map(\.id))
        if reviewMode {
            return demoRecords().contains { isReviewRecord($0, knownCategories: knownCategories) }
        }
        guard let store else { throw TrackingError.unavailable }
        if let current = openSession?.ending(at: Date()),
           isReviewRecord(current, knownCategories: knownCategories) {
            return true
        }
        return try await store.hasUncategorizedActivity(knownCategories: knownCategories)
    }

    func uncategorizedItems() async throws -> [ActivityReviewItem] {
        let categoriesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let knownCategories = Set(categoriesByID.keys)
        let interval = DateInterval(start: .distantPast, end: .distantFuture)
        let records: [ActivityRecord]
        if reviewMode {
            records = demoRecords().filter { isReviewRecord($0, knownCategories: knownCategories) }
        } else {
            guard let store else { throw TrackingError.unavailable }
            let stored = try await store.reviewRecords(knownCategories: knownCategories)
            if let current = openSession?.ending(at: Date()),
               isReviewRecord(current, knownCategories: knownCategories),
               !stored.contains(where: { $0.id == current.id }) {
                records = stored + [current]
            } else {
                records = stored
            }
        }
        return ActivityReviewItem.ranked(in: records.compactMap { record in
            record.session(in: interval, categories: categoriesByID)
        })
    }

    func categorizeReviewItem(_ item: ActivityReviewItem, as categoryID: String) throws -> Int {
        try validateCorrectionCategory(categoryID)
        guard categoryID != ActivityDefaults.uncategorizedID else { throw TrackingError.missingCategory }
        guard let match = item.match else { throw TrackingError.reviewRuleUnavailable }
        let now = Date()
        let knownCategories = Set(categories.map(\.id))
        let updatedPreferences = try preferencesWithCategoryRule(
            name: String(item.name.prefix(80)), field: match.field, pattern: match.pattern, categoryID: categoryID
        )
        let moved: Int
        if reviewMode {
            let matches = demoRecords().filter {
                isReviewRecord($0, knownCategories: knownCategories)
                    && ActivityReviewItem.identity(for: $0.identity) == item.id
            }
            for record in matches { demoCategoryIDs[record.id] = categoryID }
            moved = matches.count
        } else {
            guard let store else { throw TrackingError.unavailable }
            moved = try store.categorizeReviewItem(
                item.id, as: categoryID, knownCategories: knownCategories, saving: updatedPreferences
            )
        }
        let movesCurrent = openSession?.ending(at: now).map {
            isReviewRecord($0, knownCategories: knownCategories)
                && ActivityReviewItem.identity(for: $0.identity) == item.id
        } ?? false
        if movesCurrent {
            openSession?.categoryID = categoryID
            openSession?.hasManualCategory = true
        }
        publish(updatedPreferences, at: now)
        changes.edited()
        return moved + (movesCurrent ? 1 : 0)
    }

    private func isReviewRecord(_ record: ActivityRecord, knownCategories: Set<String>) -> Bool {
        ActivityReviewItem.includes(
            record.identity, categoryID: record.categoryID, knownCategories: knownCategories,
            startedAt: record.startedAt, endedAt: record.endedAt
        )
    }

    func saveCategoryRule(
        name: String, field: ActivityMatchField, pattern: String, categoryID: String
    ) async throws {
        try validateCorrectionCategory(categoryID)
        guard let pattern = field.normalizedPattern(pattern) else { throw TrackingError.invalidPattern(field) }
        let next = try preferencesWithCategoryRule(
            name: name, field: field, pattern: pattern, categoryID: categoryID
        )
        try apply(next)
    }

    private func preferencesWithCategoryRule(
        name: String, field: ActivityMatchField, pattern: String, categoryID: String
    ) throws -> ActivityPreferences {
        var next = preferences
        let index = next.rules.firstIndex {
            $0.field == field && $0.pattern.caseInsensitiveCompare(pattern) == .orderedSame
        }
        let existing = index.map { next.rules.remove(at: $0) }
        let rule = ActivityRule(
            id: existing?.id ?? UUID().uuidString, name: try existing?.name ?? validatedName(name),
            field: field, pattern: pattern, categoryID: categoryID
        )
        // The correction must take precedence over broader rules that also match this activity.
        next.rules.insert(rule, at: 0)
        return next
    }

    func previewCategoryChanges(
        field: ActivityMatchField, pattern: String, categoryID: String, from: Date, through: Date
    ) async throws -> CategoryChangePreview {
        try validateCorrectionCategory(categoryID)
        guard let pattern = field.normalizedPattern(pattern) else { throw TrackingError.invalidPattern(field) }
        let calendar = Calendar.current
        guard let first = calendar.dateInterval(of: .day, for: from),
              let last = calendar.dateInterval(of: .day, for: through),
              first.start <= last.start, last.start <= calendar.startOfDay(for: Date())
        else { throw TrackingError.invalidCorrectionRange }

        let interval = DateInterval(start: first.start, end: last.end)
        let knownCategories = Set(categories.map(\.id))
        if reviewMode {
            return CategoryChangePreview(
                records: demoRecords(in: interval), startingIn: interval,
                field: field, pattern: pattern, categoryID: categoryID, knownCategories: knownCategories
            )
        }
        guard let store else { throw TrackingError.unavailable }
        return try await store.previewCategoryChanges(
            startingIn: interval, field: field, pattern: pattern,
            categoryID: categoryID, knownCategories: knownCategories
        )
    }

    func applyCategoryChanges(_ preview: CategoryChangePreview) async throws {
        try validateCorrectionCategory(preview.categoryID)
        guard preview.count > 0 else { return }
        if reviewMode {
            let current = Dictionary(uniqueKeysWithValues: demoRecords().map { ($0.id, $0.categoryID) })
            guard preview.changes.allSatisfy({ current[$0.id] == $0.previousCategoryID }) else {
                throw TrackingError.stalePreview
            }
            for change in preview.changes { demoCategoryIDs[change.id] = preview.categoryID }
        } else {
            guard let store else { throw TrackingError.unavailable }
            try await store.updateCategories(preview.changes, to: preview.categoryID)
        }
        changes.edited()
    }

    func saveCategory(id: String? = nil, name: String, colorHex: String) async throws {
        let name = try validatedName(name)
        let hex = colorHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let color = hex.hasPrefix("#") ? hex : "#" + hex
        guard color.count == 7, color.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw TrackingError.invalidColor
        }
        guard !categories.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw TrackingError.duplicateCategory
        }
        var next = preferences
        if let id {
            guard let index = categories.firstIndex(where: { $0.id == id }) else { throw TrackingError.missingCategory }
            next.categories[index] = ActivityCategory(id: id, name: name, colorHex: color, isSystem: categories[index].isSystem)
        } else {
            next.categories.append(ActivityCategory(id: UUID().uuidString, name: name, colorHex: color))
        }
        try apply(next)
    }

    func deleteCategory(id: String) async throws {
        guard let category = categories.first(where: { $0.id == id }) else { throw TrackingError.missingCategory }
        guard !category.isSystem else { throw TrackingError.requiredCategory }
        var next = preferences
        next.categories.removeAll { $0.id == id }
        next.rules = next.rules.map { rule in
            guard rule.categoryID == id else { return rule }
            return ActivityRule(
                id: rule.id, name: rule.name, field: rule.field, pattern: rule.pattern,
                categoryID: ActivityDefaults.uncategorizedID, isEnabled: false
            )
        }
        if next.intent?.categoryID == id { next.intent = nil }
        try apply(next)
    }

    func saveRule(
        id: String? = nil, name: String, field: ActivityMatchField, pattern: String,
        categoryID: String, isEnabled: Bool = true
    ) async throws {
        guard categories.contains(where: { $0.id == categoryID }) else { throw TrackingError.missingCategory }
        guard let pattern = field.normalizedPattern(pattern) else { throw TrackingError.invalidPattern(field) }
        let rule = ActivityRule(
            id: id ?? UUID().uuidString, name: try validatedName(name), field: field,
            pattern: pattern, categoryID: categoryID, isEnabled: isEnabled
        )
        var next = preferences
        if let id {
            guard let index = rules.firstIndex(where: { $0.id == id }) else { throw TrackingError.missingRule }
            next.rules[index] = rule
        } else {
            next.rules.insert(rule, at: 0)
        }
        try apply(next)
    }

    func deleteRule(id: String) async throws {
        var next = preferences
        next.rules.removeAll { $0.id == id }
        try apply(next)
    }

    func moveRule(id: String, offset: Int) async throws {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { throw TrackingError.missingRule }
        let (destination, overflow) = index.addingReportingOverflow(offset)
        guard !overflow, rules.indices.contains(destination), destination != index else { return }
        var next = preferences
        let rule = next.rules.remove(at: index)
        next.rules.insert(rule, at: destination)
        try apply(next)
    }

    func startIntent(
        categoryID: String, duration: TimeInterval, field: ActivityMatchField?, pattern: String?, websiteDomains: [String]
    ) async throws {
        guard let category = categories.first(where: { $0.id == categoryID }) else { throw TrackingError.missingCategory }
        guard duration.isFinite, (60...(24 * 60 * 60)).contains(duration) else { throw TrackingError.invalidDuration }
        var matchPattern: String?
        var matchedDomains: [String]?
        if let field {
            if field.isWebsite {
                let domains = DomainRules.normalizedList(websiteDomains)
                guard !domains.isEmpty else { throw TrackingError.missingIntentSites }
                matchedDomains = domains
            } else {
                guard let value = pattern.flatMap(field.normalizedPattern) else { throw TrackingError.invalidPattern(field) }
                matchPattern = value
            }
        }
        let now = Date()
        var next = preferences
        next.intent = ActivityIntent(
            id: UUID().uuidString, name: category.name, categoryID: categoryID,
            startedAt: now, endsAt: now.addingTimeInterval(duration),
            field: field, pattern: matchPattern, websiteDomains: matchedDomains
        )
        try apply(next, at: now)
    }

    func stopIntent() async throws {
        var next = preferences
        next.intent = nil
        try apply(next)
    }

    private func validatedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(trimmed.count) else { throw TrackingError.invalidName }
        return trimmed
    }

    private func validateCorrectionCategory(_ id: String) throws {
        guard id != ActivityDefaults.breakID, categories.contains(where: { $0.id == id }) else {
            throw TrackingError.missingCategory
        }
    }

    private func demoRecords(in interval: DateInterval? = nil) -> [ActivityRecord] {
        let calendar = Calendar.current
        guard let today = calendar.dateInterval(of: .day, for: Date()),
              let earliest = calendar.date(byAdding: .day, value: -ActivityDemo.lookbackDays, to: today.start)
        else { return [] }
        var start = max(earliest, interval?.start ?? earliest)
        let end = min(today.end, interval?.end ?? today.end)
        var records: [ActivityRecord] = []
        while start < end, let day = calendar.dateInterval(of: .day, for: start) {
            records.append(contentsOf: ActivityDemo.records(for: day, calendar: calendar))
            start = day.end
        }
        return records.map { record in
            guard let categoryID = demoCategoryIDs[record.id] else { return record }
            return ActivityRecord(
                id: record.id, startedAt: record.startedAt, endedAt: record.endedAt,
                identity: record.identity, categoryID: categoryID, deviceID: record.deviceID
            )
        }
    }

    private func apply(_ preferences: ActivityPreferences, at date: Date = Date()) throws {
        if !reviewMode {
            guard let store else { throw TrackingError.unavailable }
            try store.save(preferences)
        }
        publish(preferences, at: date)
    }

    private func publish(_ preferences: ActivityPreferences, at date: Date) {
        self.preferences = preferences
        let categoriesChanged = categories != preferences.categories
        if categoriesChanged { categories = preferences.categories }
        if rules != preferences.rules { rules = preferences.rules }
        if activeIntent != preferences.intent {
            activeIntent = preferences.intent
            scheduleIntentExpiry()
        }
        let movedVisit = transition(to: openSession?.identity, at: date)
        if categoriesChanged || movedVisit { changes.edited() }
    }

    private func scheduleIntentExpiry() {
        intentTimer?.invalidate()
        intentTimer = nil
        guard let intent = activeIntent else { return }
        let timer = Timer(fire: intent.endsAt, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expireIntent(intent) }
        }
        RunLoop.main.add(timer, forMode: .common)
        intentTimer = timer
    }

    private func expireIntent(_ intent: ActivityIntent) {
        guard activeIntent?.id == intent.id else { return }
        var next = preferences
        next.intent = nil
        do {
            try apply(next, at: intent.endsAt)
        } catch {
            logger.error("Couldn’t save the end of an intent session: \(String(reflecting: error), privacy: .private)")
            preferences = next
            activeIntent = nil
            intentTimer = nil
            transition(to: openSession?.identity, at: intent.endsAt)
        }
        onIntentExpired?(intent)
    }

    private func presenceChanged(_ state: ActivityPresenceObserver.State) {
        switch state {
        case .active:
            foreground.start()
        case .idle(let since):
            let isBrowserExcluded = foreground.isBrowserExcluded
            foreground.stop()
            foregroundActivity = nil
            discardActivity(after: since)
            transition(to: isBrowserExcluded ? nil : .idle, at: since)
        case .suspended:
            foreground.stop()
            foregroundActivity = nil
            transition(to: nil, at: Date())
        }
    }

    /// Follows the website blocker, so time on the blocked screen isn't recorded.
    func updateBlockedPages(_ next: BlockedPages) {
        guard blockedPages != next else { return }
        blockedPages = next
        // The page in front may have just become blocked or available again.
        if let foregroundActivity { foregroundChanged(to: foregroundActivity, at: Date()) }
    }

    private func foregroundChanged(to identity: ActivityIdentity?, at date: Date) {
        foregroundActivity = identity
        transition(to: identity.flatMap { blockedPages.covers($0) ? nil : $0 }, at: date)
    }

    /// Window titles and pages can change on their own after the user leaves, so visits from
    /// that time may already be saved.
    private func discardActivity(after date: Date) {
        if let session = openSession, session.startedAt >= date { openSession = nil }
        guard let store, !writeFailed else { return }
        store.discardActivity(from: date, to: Date()) { [weak self] error in
            Task { @MainActor in
                guard let self, self.store === store else { return }
                self.logger.error("Couldn’t trim idle activity: \(String(reflecting: error), privacy: .private)")
                self.writeFailed = true
                self.refreshPermission()
            }
        }
        changes.recorded()
    }

    /// Ends the visit underway and starts the next, if there is one. False when nothing changed.
    @discardableResult
    private func transition(to identity: ActivityIdentity?, at date: Date) -> Bool {
        let boundary = max(date, openSession?.startedAt ?? date)
        let categoryID = identity.map {
            if let session = openSession, session.identity == $0, session.hasManualCategory {
                return session.categoryID
            }
            return ActivityClassifier.categoryID(
                for: $0, at: boundary, rules: rules, intent: activeIntent,
                browsingCategoryID: preferences.browsingCategoryID
            )
        }
        guard openSession?.identity != identity || openSession?.categoryID != categoryID else { return false }
        if let finished = openSession?.ending(at: boundary), let store, !writeFailed {
            store.append(finished) { [weak self] error in
                Task { @MainActor in
                    guard let self, self.store === store else { return }
                    self.logger.error("Couldn’t write an activity session: \(String(reflecting: error), privacy: .private)")
                    self.writeFailed = true
                    self.refreshPermission()
                }
            }
        }
        if let identity, let categoryID {
            openSession = OpenSession(startedAt: boundary, identity: identity, categoryID: categoryID)
        } else {
            openSession = nil
        }
        changes.recorded()
        return true
    }

    private func watchPermissionChange(_ name: Notification.Name, in center: NotificationCenter) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermission() }
        }
        permissionObservers.append((center, observer))
    }
}

private enum TrackingError: LocalizedError {
    case invalidDate, invalidColor, invalidName, duplicateCategory, missingCategory, requiredCategory
    case invalidPattern(ActivityMatchField), missingIntentSites, missingRule, invalidDuration, unavailable
    case invalidCorrectionRange, missingVisit, stalePreview, reviewRuleUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidDate: "This day couldn’t be loaded."
        case .invalidCorrectionRange: "Choose a start and end day in order, through today."
        case .invalidColor: "Choose a six-digit hex color."
        case .invalidName: "Enter a name with 1 to 80 characters."
        case .duplicateCategory: "A category with that name already exists."
        case .missingCategory: "Choose an existing category."
        case .requiredCategory: "This category is required for tracking."
        case .invalidPattern(let field):
            field.isWebsite
                ? "Enter a valid website domain, such as youtube.com."
                : "Enter a match with 1 to 255 characters."
        case .missingIntentSites: "Select at least one site."
        case .missingRule: "This rule no longer exists."
        case .missingVisit: "This visit can’t be changed."
        case .stalePreview: "Some visits changed. Preview the range again before applying."
        case .reviewRuleUnavailable: "This app or site does not have a usable identifier for a rule."
        case .invalidDuration: "Use a duration between 1 minute and 24 hours."
        case .unavailable: "The local activity database isn’t available."
        }
    }
}
