import Foundation
import SQLite3
import StryvCore

struct ActivityPreferences: Codable {
    var categories = ActivityDefaults.categories
    var rules = ActivityDefaults.rules
    var intent: ActivityIntent?
    var paused = false

    var browsingCategoryID: String? {
        let browsing = ActivityDefaults.browsingCategory
        return categories.first { $0.id == browsing.id }?.id
            ?? categories.first { $0.name.caseInsensitiveCompare(browsing.name) == .orderedSame }?.id
    }
}

struct ActivityRecord: Sendable {
    let id: String
    let startedAt: Date
    let endedAt: Date
    let identity: ActivityIdentity
    let categoryID: String
    /// The iPhone or iPad the visit came from, by its Biome device id. Nil for this Mac.
    var deviceID: String? = nil

    var device: ActivityDeviceKind { deviceID == nil ? .mac : .phone }

    func session(in interval: DateInterval, categories: [String: ActivityCategory]) -> ActivitySession? {
        let start = max(startedAt, interval.start)
        let end = min(endedAt, interval.end)
        guard end > start,
              let category = categories[categoryID] ?? categories[ActivityDefaults.uncategorizedID] else { return nil }
        return ActivitySession(id: id, startedAt: start, endedAt: end, activity: identity, category: category, device: device)
    }
}

/// An iPhone or iPad whose Screen Time reaches this Mac, and what Stryv last imported from it.
struct SyncedDevice: Sendable, Equatable {
    let id: String
    let name: String
    /// The segment files' names, sizes and dates when last imported, to skip unchanged folders.
    let signature: String?
    let importedAt: Date?
}

struct StoredAppName: Sendable {
    let name: String?
    let lookedUpAt: Date
}

/// What Stryv holds from iPhones and iPads.
struct PhoneActivitySummary: Sendable, Equatable {
    var visits = 0
    var latest: Date?
}

struct ActivityCategoryChange: Sendable {
    let id: String
    let previousCategoryID: String?
}

struct CategoryChangePreview: Sendable {
    let categoryID: String
    let changes: [ActivityCategoryChange]
    let seconds: TimeInterval

    var count: Int { changes.count }

    init(
        records: [ActivityRecord], startingIn interval: DateInterval,
        field: ActivityMatchField, pattern: String, categoryID: String, knownCategories: Set<String>
    ) {
        self.init(
            startingIn: interval, field: field, pattern: pattern, categoryID: categoryID, knownCategories: knownCategories
        ) { add in records.forEach(add) }
    }

    /// Checks each visit as `forEach` reads it, so a long history isn't held in memory.
    init(
        startingIn interval: DateInterval, field: ActivityMatchField, pattern: String, categoryID: String,
        knownCategories: Set<String>, forEach: ((ActivityRecord) -> Void) throws -> Void
    ) rethrows {
        self.categoryID = categoryID
        var changes: [ActivityCategoryChange] = []
        var seconds: TimeInterval = 0
        try forEach { record in
            let displayedCategory = knownCategories.contains(record.categoryID)
                ? record.categoryID : ActivityDefaults.uncategorizedID
            guard !record.identity.isBreak, displayedCategory != categoryID,
                  record.startedAt >= interval.start, record.startedAt < interval.end,
                  record.endedAt > record.startedAt,
                  field.matches(pattern, activity: record.identity)
            else { return }
            changes.append(ActivityCategoryChange(id: record.id, previousCategoryID: record.categoryID))
            seconds += record.endedAt.timeIntervalSince(record.startedAt)
        }
        self.changes = changes
        self.seconds = seconds
    }
}

/// A single connection owned by its serial queue, including all statements and writes.
final class ActivityStore: @unchecked Sendable {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let mirroringRecord = """
        device_id IS NULL AND is_break = 0
            AND bundle_identifier = '\(ActivityDevices.mirroringBundleID)' COLLATE NOCASE
        """

    /// A phone app can stay in the synced focus stream after its Mirroring visit on this Mac ends.
    /// Use the Mac's end for a visit that began during Mirroring. The original imported end stays
    /// in the database so the correction follows the available Mac history, even on a later read.
    /// Only apply it when a single synced phone can be matched to the Mirroring visit.
    private static let countedEnd = """
        CASE WHEN device_id = (
            SELECT min(id) FROM synced_devices WHERE name NOT LIKE '%iPad%'
            HAVING count(*) = 1
        ) THEN coalesce((
            SELECT min(mirror.ended_at)
            FROM activity_sessions AS mirror
            WHERE \(mirroringRecord)
                AND mirror.started_at <= activity_sessions.started_at
                AND mirror.ended_at > activity_sessions.started_at
                AND mirror.ended_at < activity_sessions.ended_at
        ), ended_at) ELSE ended_at END
        """

    private let queue = DispatchQueue(label: "com.stryv.activity-store", qos: .utility)
    private let connection: OpaquePointer
    /// Statements that run over and over, kept ready. Only used on `queue`.
    private var prepared: [String: OpaquePointer] = [:]
    /// The longest saved visit, once a range has been read. See `select(in:)`.
    private var longestVisit: TimeInterval?
    /// Every category a saved visit has, once asked for. It can also hold ones no longer used.
    private var savedCategories: Set<String>?

    init(url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw StoreError.openFailed
        }
        connection = handle
    }

    deinit {
        prepared.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(connection)
    }

    func load() throws -> ActivityPreferences {
        try queue.sync {
            sqlite3_busy_timeout(connection, 1500)
            let version = try statement("PRAGMA user_version") { query in
                try step(query) == SQLITE_ROW ? sqlite3_column_int(query, 0) : 0
            }
            guard version <= 3 else { throw StoreError.unsupportedVersion }
            if version == 0 {
                try execute("""
                    BEGIN;
                    CREATE TABLE IF NOT EXISTS tracking_preferences (
                        id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS activity_sessions (
                        id TEXT PRIMARY KEY NOT NULL,
                        started_at REAL NOT NULL,
                        ended_at REAL NOT NULL,
                        app_name TEXT NOT NULL,
                        bundle_identifier TEXT NOT NULL,
                        window_title TEXT,
                        domain TEXT,
                        is_break INTEGER NOT NULL,
                        category_id TEXT NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS activity_sessions_ended_at ON activity_sessions(ended_at);
                    PRAGMA user_version = 1;
                    COMMIT;
                    """)
            }
            let preferences = version < 2
                ? try migrateBrowsingCategory() : try loadStoredPreferences() ?? ActivityPreferences()
            if version < 3 { try migrateDevices() }
            // A visit is saved every few seconds. With a write-ahead log each one writes a few
            // pages instead of rewriting a journal file, and is as safe: every save is still
            // synced to disk before the next.
            try execute("PRAGMA journal_mode = WAL")
            // Keep review and Mirroring lookups on their small subsets of visits.
            try execute("""
                CREATE INDEX IF NOT EXISTS activity_sessions_uncategorized ON activity_sessions(category_id)
                    WHERE category_id = 'uncategorized' AND is_break = 0;
                CREATE INDEX IF NOT EXISTS activity_sessions_mirroring ON activity_sessions(ended_at, started_at)
                    WHERE \(Self.mirroringRecord);
                """)
            return preferences
        }
    }

    /// Version 3: visits from an iPhone or iPad carry their device. Mac visits keep a null device.
    private func migrateDevices() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                ALTER TABLE activity_sessions ADD COLUMN device_id TEXT;
                CREATE INDEX IF NOT EXISTS activity_sessions_device
                    ON activity_sessions(device_id) WHERE device_id IS NOT NULL;
                CREATE TABLE IF NOT EXISTS synced_devices (
                    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, signature TEXT, imported_at REAL
                );
                CREATE TABLE IF NOT EXISTS app_names (
                    bundle_identifier TEXT PRIMARY KEY NOT NULL, name TEXT, looked_up_at REAL NOT NULL
                );
                PRAGMA user_version = 3;
                """)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func loadStoredPreferences() throws -> ActivityPreferences? {
        try statement("SELECT payload FROM tracking_preferences WHERE id = 1") { query in
            guard try step(query) == SQLITE_ROW else { return nil }
            guard let bytes = sqlite3_column_blob(query, 0) else { throw StoreError.invalidPreferences }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0)))
            return try JSONDecoder().decode(ActivityPreferences.self, from: data)
        }
    }

    private func migrateBrowsingCategory() throws -> ActivityPreferences {
        try execute("BEGIN IMMEDIATE")
        do {
            var preferences = try loadStoredPreferences() ?? ActivityPreferences()
            let existingBrowsingID = preferences.browsingCategoryID
            if existingBrowsingID == nil {
                preferences.categories.append(ActivityDefaults.browsingCategory)
                try writePreferences(preferences)
            }
            let browserIDs = ActivityBrowser.bundleIdentifiers.sorted()
            let placeholders = Array(repeating: "?", count: browserIDs.count).joined(separator: ", ")
            try statement("""
                UPDATE activity_sessions SET category_id = ?
                WHERE category_id = ? AND is_break = 0
                  AND (domain IS NULL OR trim(domain, char(9, 10, 11, 12, 13, 32)) = '')
                  AND bundle_identifier COLLATE NOCASE IN (\(placeholders))
                """) { query in
                try bind(existingBrowsingID ?? ActivityDefaults.browsingCategory.id, to: query, at: 1)
                try bind(ActivityDefaults.uncategorizedID, to: query, at: 2)
                for (index, bundleID) in browserIDs.enumerated() {
                    try bind(bundleID, to: query, at: Int32(index + 3))
                }
                _ = try step(query)
            }
            try execute("PRAGMA user_version = 2; COMMIT;")
            return preferences
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func save(_ preferences: ActivityPreferences) throws {
        try queue.sync { try writePreferences(preferences) }
    }

    private func writePreferences(_ preferences: ActivityPreferences) throws {
        let data = try JSONEncoder().encode(preferences)
        try statement("REPLACE INTO tracking_preferences (id, payload) VALUES (1, ?)") { query in
            let result = data.withUnsafeBytes { buffer in
                sqlite3_bind_blob(query, 1, buffer.baseAddress, Int32(buffer.count), Self.transient)
            }
            guard result == SQLITE_OK else { throw databaseError }
            _ = try step(query)
        }
    }

    func append(_ record: ActivityRecord, onFailure: @escaping @Sendable (Error) -> Void) {
        queue.async {
            do {
                try self.insert(record)
            } catch {
                onFailure(error)
            }
        }
    }

    /// Removes saved activity between two times, shortening a visit that was already underway.
    func discardActivity(from start: Date, to end: Date, onFailure: @escaping @Sendable (Error) -> Void) {
        queue.async {
            do {
                try self.deleteActivity(from: start, to: end)
            } catch {
                onFailure(error)
            }
        }
    }

    func flush() { queue.sync {} }

    /// Reads for something on screen, ahead of the background priority saves run at.
    private func read<Value: Sendable>(_ body: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async(qos: .userInitiated, flags: .enforceQoS) {
                continuation.resume(with: Result(catching: body))
            }
        }
    }

    func records(in interval: DateInterval) async throws -> [ActivityRecord] {
        try await read { try self.select(in: interval) }
    }

    func reviewRecords(knownCategories: Set<String>) async throws -> [ActivityRecord] {
        try await read { try self.selectReviewRecords(knownCategories: knownCategories) }
    }

    func hasUncategorizedActivity(knownCategories: Set<String>) async throws -> Bool {
        try await read {
            try self.reviewQuery(columns: "1", limit: "LIMIT 1", knownCategories: knownCategories) { query in
                try self.step(query) == SQLITE_ROW
            } ?? false
        }
    }

    private func selectReviewRecords(knownCategories: Set<String>) throws -> [ActivityRecord] {
        try reviewQuery(
            columns: "id, started_at, \(Self.countedEnd), app_name, bundle_identifier, NULL, domain, is_break, category_id, device_id",
            knownCategories: knownCategories, read: readRecords
        ) ?? []
    }

    /// Reads visits that are uncategorized or whose category was deleted. Returns nil, without
    /// looking through the history, when no saved visit has such a category.
    private func reviewQuery<T>(
        columns: String, limit: String = "", knownCategories: Set<String>, read: (OpaquePointer) throws -> T
    ) throws -> T? {
        let saved = try savedCategories ?? selectSavedCategories()
        savedCategories = saved
        let deleted = saved.subtracting(knownCategories).subtracting([ActivityDefaults.uncategorizedID]).sorted()
        guard !deleted.isEmpty || saved.contains(ActivityDefaults.uncategorizedID) else { return nil }
        // Written out so SQLite can use the index on uncategorized visits.
        var condition = "category_id = 'uncategorized'"
        if !deleted.isEmpty {
            condition = "(\(condition) OR category_id IN (\(Array(repeating: "?", count: deleted.count).joined(separator: ", "))))"
        }
        return try statement("""
            SELECT \(columns)
            FROM activity_sessions
            WHERE is_break = 0 AND ended_at > started_at AND \(condition)
            \(limit)
            """) { query in
            for (index, category) in deleted.enumerated() {
                try bind(category, to: query, at: Int32(index + 1))
            }
            return try read(query)
        }
    }

    private func selectSavedCategories() throws -> Set<String> {
        try statement("SELECT DISTINCT category_id FROM activity_sessions") { query in
            var categories: Set<String> = []
            while try step(query) == SQLITE_ROW {
                if let category = string(query, 0) { categories.insert(category) }
            }
            return categories
        }
    }

    func categorizeReviewItem(
        _ id: ActivityUsageID, as categoryID: String,
        knownCategories: Set<String>, saving preferences: ActivityPreferences
    ) throws -> Int {
        try queue.sync {
            try execute("BEGIN IMMEDIATE")
            do {
                let changes = try selectReviewRecords(knownCategories: knownCategories)
                    .filter { ActivityReviewItem.identity(for: $0.identity) == id }
                    .map { ActivityCategoryChange(id: $0.id, previousCategoryID: $0.categoryID) }
                try writeCategories(changes, to: categoryID)
                try writePreferences(preferences)
                try execute("COMMIT")
                return changes.count
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    func previewCategoryChanges(
        startingIn interval: DateInterval, field: ActivityMatchField, pattern: String,
        categoryID: String, knownCategories: Set<String>
    ) async throws -> CategoryChangePreview {
        try await read {
            try CategoryChangePreview(
                startingIn: interval, field: field, pattern: pattern, categoryID: categoryID, knownCategories: knownCategories
            ) { check in try self.select(in: interval, forEach: check) }
        }
    }

    func updateCategories(_ changes: [ActivityCategoryChange], to categoryID: String) async throws {
        guard !changes.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result {
                    try self.updateStoredCategories(changes, to: categoryID)
                })
            }
        }
    }

    private func updateStoredCategories(_ changes: [ActivityCategoryChange], to categoryID: String) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try writeCategories(changes, to: categoryID)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func writeCategories(_ changes: [ActivityCategoryChange], to categoryID: String) throws {
        guard !changes.isEmpty else { return }
        savedCategories?.insert(categoryID)
        try statement("""
            UPDATE activity_sessions SET category_id = ?1
            WHERE id = ?2 AND is_break = 0 AND (?3 IS NULL OR category_id = ?3)
            """) { query in
            for change in changes {
                try bind(categoryID, to: query, at: 1)
                try bind(change.id, to: query, at: 2)
                try bind(change.previousCategoryID, to: query, at: 3)
                _ = try step(query)
                guard sqlite3_changes(connection) == 1 else {
                    throw change.previousCategoryID == nil ? StoreError.missingVisit : StoreError.stalePreview
                }
                guard sqlite3_reset(query) == SQLITE_OK else { throw databaseError }
            }
        }
    }

    private func insert(_ record: ActivityRecord) throws {
        noteSaving(record)
        try statement("""
            INSERT INTO activity_sessions
                (id, started_at, ended_at, app_name, bundle_identifier, window_title, domain, is_break, category_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, keep: true) { query in
            try bind(record.id, to: query, at: 1)
            guard sqlite3_bind_double(query, 2, record.startedAt.timeIntervalSinceReferenceDate) == SQLITE_OK,
                  sqlite3_bind_double(query, 3, record.endedAt.timeIntervalSinceReferenceDate) == SQLITE_OK,
                  sqlite3_bind_int(query, 8, record.identity.isBreak ? 1 : 0) == SQLITE_OK else { throw databaseError }
            try bind(record.identity.appName, to: query, at: 4)
            try bind(record.identity.bundleIdentifier, to: query, at: 5)
            try bind(record.identity.windowTitle, to: query, at: 6)
            try bind(record.identity.domain, to: query, at: 7)
            try bind(record.categoryID, to: query, at: 9)
            _ = try step(query)
        }
    }

    /// Keeps what's remembered about the saved visits true for one more.
    private func noteSaving(_ record: ActivityRecord) {
        savedCategories?.insert(record.categoryID)
        if let longest = longestVisit {
            longestVisit = max(longest, record.endedAt.timeIntervalSince(record.startedAt))
        }
    }

    private func deleteActivity(from start: Date, to end: Date) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            for sql in [
                // Only this Mac's visits: idle time on the Mac says nothing about the phone.
                "DELETE FROM activity_sessions WHERE device_id IS NULL AND is_break = 0 AND started_at >= ?1 AND ended_at > ?1 AND ended_at <= ?2",
                "UPDATE activity_sessions SET ended_at = ?1 WHERE device_id IS NULL AND is_break = 0 AND started_at < ?1 AND ended_at > ?1 AND ended_at <= ?2",
            ] {
                try statement(sql) { query in
                    guard sqlite3_bind_double(query, 1, start.timeIntervalSinceReferenceDate) == SQLITE_OK,
                          sqlite3_bind_double(query, 2, end.timeIntervalSinceReferenceDate) == SQLITE_OK
                    else { throw databaseError }
                    _ = try step(query)
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func select(in interval: DateInterval) throws -> [ActivityRecord] {
        var records: [ActivityRecord] = []
        try select(in: interval) { records.append($0) }
        return records
    }

    private func select(in interval: DateInterval, forEach body: (ActivityRecord) -> Void) throws {
        // Visits are indexed by when they ended. One that overlaps the interval ended no later
        // than the interval's end plus the longest visit, so nothing after that is read.
        let longest = try longestVisit ?? statement("SELECT max(ended_at - started_at) FROM activity_sessions") { query in
            try step(query) == SQLITE_ROW ? sqlite3_column_double(query, 0) : 0
        }
        longestVisit = longest
        try statement("""
            SELECT id, started_at, \(Self.countedEnd), app_name, bundle_identifier, window_title, domain, is_break, category_id, device_id
            FROM activity_sessions WHERE ended_at > ?1 AND ended_at < ?3 AND started_at < ?2 ORDER BY started_at
            """, keep: true) { query in
            let end = interval.end.timeIntervalSinceReferenceDate
            guard sqlite3_bind_double(query, 1, interval.start.timeIntervalSinceReferenceDate) == SQLITE_OK,
                  sqlite3_bind_double(query, 2, end) == SQLITE_OK,
                  sqlite3_bind_double(query, 3, end + longest + 1) == SQLITE_OK
            else { throw databaseError }
            try readRecords(query) { record in
                if record.endedAt > interval.start { body(record) }
            }
        }
    }

    private func readRecords(_ query: OpaquePointer) throws -> [ActivityRecord] {
        var records: [ActivityRecord] = []
        try readRecords(query) { records.append($0) }
        return records
    }

    private func readRecords(_ query: OpaquePointer, forEach body: (ActivityRecord) -> Void) throws {
        // The same few apps, sites and categories fill these columns, so their text is shared.
        var texts = SharedTexts()
        while try step(query) == SQLITE_ROW {
            guard let id = string(query, 0), let name = texts.string(query, 3),
                  let bundleID = texts.string(query, 4), let categoryID = texts.string(query, 8)
            else { throw StoreError.invalidSession }
            body(ActivityRecord(
                id: id,
                startedAt: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(query, 1)),
                endedAt: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(query, 2)),
                identity: ActivityIdentity(
                    appName: name, bundleIdentifier: bundleID,
                    windowTitle: texts.string(query, 5), domain: texts.string(query, 6), isBreak: sqlite3_column_int(query, 7) == 1
                ),
                categoryID: categoryID,
                deviceID: texts.string(query, 9)
            ))
        }
    }

    // MARK: iPhone and iPad

    func syncedDevices() throws -> [SyncedDevice] {
        try queue.sync {
            try statement("SELECT id, name, signature, imported_at FROM synced_devices ORDER BY name") { query in
                var devices: [SyncedDevice] = []
                while try step(query) == SQLITE_ROW {
                    guard let id = string(query, 0), let name = string(query, 1) else { continue }
                    devices.append(SyncedDevice(
                        id: id, name: name, signature: string(query, 2), importedAt: date(query, 3)
                    ))
                }
                return devices
            }
        }
    }

    /// Saves one device's sessions and the state of its files in one transaction. A session
    /// imported before keeps its category, so a visit the user moved stays moved. Its end and
    /// name follow the newest read.
    func importPhoneSessions(_ records: [ActivityRecord], device: SyncedDevice) throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE")
            do {
                try statement("""
                    INSERT INTO activity_sessions
                        (id, started_at, ended_at, app_name, bundle_identifier, window_title, domain, is_break, category_id, device_id)
                    VALUES (?1, ?2, ?3, ?4, ?5, NULL, NULL, 0, ?6, ?7)
                    ON CONFLICT(id) DO UPDATE SET ended_at = excluded.ended_at, app_name = excluded.app_name
                    """) { query in
                    for record in records {
                        noteSaving(record)
                        try bind(record.id, to: query, at: 1)
                        guard sqlite3_bind_double(query, 2, record.startedAt.timeIntervalSinceReferenceDate) == SQLITE_OK,
                              sqlite3_bind_double(query, 3, record.endedAt.timeIntervalSinceReferenceDate) == SQLITE_OK
                        else { throw databaseError }
                        try bind(record.identity.appName, to: query, at: 4)
                        try bind(record.identity.bundleIdentifier, to: query, at: 5)
                        try bind(record.categoryID, to: query, at: 6)
                        try bind(device.id, to: query, at: 7)
                        _ = try step(query)
                        guard sqlite3_reset(query) == SQLITE_OK else { throw databaseError }
                    }
                }
                // Screens Stryv no longer counts, such as Control Center, leave earlier imports too.
                let ignored = PhoneAppFocus.ignoredBundleIdentifiers.sorted()
                let placeholders = Array(repeating: "?", count: ignored.count).joined(separator: ", ")
                try statement("""
                    DELETE FROM activity_sessions WHERE device_id = ?1
                      AND (bundle_identifier LIKE 'com.apple.springboard.%' OR bundle_identifier IN (\(placeholders)))
                    """) { query in
                    try bind(device.id, to: query, at: 1)
                    for (index, bundle) in ignored.enumerated() { try bind(bundle, to: query, at: Int32(index + 2)) }
                    _ = try step(query)
                }
                try statement("REPLACE INTO synced_devices (id, name, signature, imported_at) VALUES (?, ?, ?, ?)") { query in
                    try bind(device.id, to: query, at: 1)
                    try bind(device.name, to: query, at: 2)
                    try bind(device.signature, to: query, at: 3)
                    guard sqlite3_bind_double(query, 4, (device.importedAt ?? Date()).timeIntervalSinceReferenceDate) == SQLITE_OK
                    else { throw databaseError }
                    _ = try step(query)
                }
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    func phoneActivitySummary() throws -> PhoneActivitySummary {
        try queue.sync {
            try statement("SELECT count(*), max(\(Self.countedEnd)) FROM activity_sessions WHERE device_id IS NOT NULL") { query in
                guard try step(query) == SQLITE_ROW else { return PhoneActivitySummary() }
                return PhoneActivitySummary(visits: Int(sqlite3_column_int64(query, 0)), latest: date(query, 1))
            }
        }
    }

    /// Removes everything imported from iPhones and iPads, and what Stryv knew about them.
    func deletePhoneActivity() throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE")
            do {
                try execute("DELETE FROM activity_sessions WHERE device_id IS NOT NULL; DELETE FROM synced_devices;")
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    /// Names found for bundle ids, and bundle ids looked up without finding one (a nil name).
    func appNames() throws -> [String: StoredAppName] {
        try queue.sync {
            try statement("SELECT bundle_identifier, name, looked_up_at FROM app_names") { query in
                var names: [String: StoredAppName] = [:]
                while try step(query) == SQLITE_ROW {
                    guard let bundle = string(query, 0), let lookedUpAt = date(query, 2) else { continue }
                    names[bundle] = StoredAppName(name: string(query, 1), lookedUpAt: lookedUpAt)
                }
                return names
            }
        }
    }

    /// Remembers a lookup, and renames the bundle's iPhone and iPad visits when it found a name.
    func saveAppName(_ name: String?, for bundleIdentifier: String, at date: Date) throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE")
            do {
                try statement("REPLACE INTO app_names (bundle_identifier, name, looked_up_at) VALUES (?, ?, ?)") { query in
                    try bind(bundleIdentifier, to: query, at: 1)
                    try bind(name, to: query, at: 2)
                    guard sqlite3_bind_double(query, 3, date.timeIntervalSinceReferenceDate) == SQLITE_OK else { throw databaseError }
                    _ = try step(query)
                }
                if let name {
                    try statement("""
                        UPDATE activity_sessions SET app_name = ?1 WHERE device_id IS NOT NULL AND bundle_identifier = ?2
                        """) { query in
                        try bind(name, to: query, at: 1)
                        try bind(bundleIdentifier, to: query, at: 2)
                        _ = try step(query)
                    }
                }
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    private func date(_ query: OpaquePointer, _ index: Int32) -> Date? {
        sqlite3_column_type(query, index) == SQLITE_NULL
            ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(query, index))
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError }
    }

    /// Runs one statement. With `keep`, it stays prepared for the next time.
    private func statement<Value>(_ sql: String, keep: Bool = false, _ body: (OpaquePointer) throws -> Value) throws -> Value {
        if let query = prepared[sql] {
            defer { sqlite3_reset(query); sqlite3_clear_bindings(query) }
            return try body(query)
        }
        var query: OpaquePointer?
        guard sqlite3_prepare_v3(
            connection, sql, -1, keep ? UInt32(SQLITE_PREPARE_PERSISTENT) : 0, &query, nil
        ) == SQLITE_OK, let query else { throw databaseError }
        if keep { prepared[sql] = query }
        defer {
            if keep { sqlite3_reset(query); sqlite3_clear_bindings(query) } else { sqlite3_finalize(query) }
        }
        return try body(query)
    }

    private func step(_ query: OpaquePointer) throws -> Int32 {
        let result = sqlite3_step(query)
        guard result == SQLITE_DONE || result == SQLITE_ROW else { throw databaseError }
        return result
    }

    private func bind(_ value: String?, to query: OpaquePointer, at index: Int32) throws {
        let result: Int32
        if let value {
            result = value.withCString { sqlite3_bind_text(query, index, $0, -1, Self.transient) }
        } else {
            result = sqlite3_bind_null(query, index)
        }
        guard result == SQLITE_OK else { throw databaseError }
    }

    private func string(_ query: OpaquePointer, _ index: Int32) -> String? {
        guard let value = sqlite3_column_text(query, index) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(query, index))), as: UTF8.self)
    }

    private var databaseError: StoreError {
        StoreError.sqlite(String(cString: sqlite3_errmsg(connection)))
    }
}

/// Reuses one string for each repeated value while reading rows, by comparing the bytes with
/// the last value that landed in the same slot.
private struct SharedTexts {
    private var slots = [String?](repeating: nil, count: 512)

    mutating func string(_ query: OpaquePointer, _ index: Int32) -> String? {
        guard let value = sqlite3_column_text(query, index) else { return nil }
        let bytes = UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(query, index)))
        // The length and a few bytes from each end tell nearly all of them apart.
        var hash = UInt64(bytes.count)
        for offset in 0..<min(4, bytes.count) {
            hash = (hash &* 31 &+ UInt64(bytes[offset])) &* 31 &+ UInt64(bytes[bytes.count - 1 - offset])
        }
        let slot = Int(truncatingIfNeeded: hash % UInt64(slots.count))
        if let known = slots[slot], known.utf8.count == bytes.count,
           known.utf8.withContiguousStorageIfAvailable({ memcmp($0.baseAddress!, value, bytes.count) == 0 || bytes.isEmpty }) == true {
            return known
        }
        let text = String(decoding: bytes, as: UTF8.self)
        slots[slot] = text
        return text
    }
}

private enum StoreError: LocalizedError {
    case openFailed, unsupportedVersion, invalidPreferences, invalidSession, sqlite(String)
    case missingVisit, stalePreview

    var errorDescription: String? {
        switch self {
        case .openFailed: "Stryv couldn’t open its local activity database."
        case .unsupportedVersion: "This activity database needs a newer version of Stryv."
        case .invalidPreferences: "Stryv couldn’t read its tracking settings."
        case .invalidSession: "Stryv couldn’t read an activity session."
        case .missingVisit: "This visit can’t be changed."
        case .stalePreview: "Some visits changed. Preview the range again before applying."
        case .sqlite: "Stryv couldn’t access its local activity database."
        }
    }
}
