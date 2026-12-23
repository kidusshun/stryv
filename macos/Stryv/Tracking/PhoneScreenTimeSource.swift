import Foundation
import SQLite3
import StryvCore

/// Reads iPhone and iPad Screen Time that iCloud delivers to this Mac, from Biome's
/// `App.InFocus/remote/<device>` folders. Read-only: it never writes to Apple's files.
///
/// macOS protects these folders. Stryv needs Full Disk Access to read them.
struct PhoneScreenTimeSource: Sendable {
    enum Access: Equatable, Sendable {
        case granted
        case needsFullDiskAccess
        /// Readable, but no iPhone or iPad shares Screen Time with this Mac yet.
        case notSharing
    }

    struct Device: Equatable, Sendable {
        let id: String
        let name: String
        let folder: URL
    }

    let library: URL

    init(library: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library")) {
        self.library = library
    }

    private var stream: URL { library.appendingPathComponent("Biome/streams/restricted/App.InFocus") }
    private var remote: URL { stream.appendingPathComponent("remote") }
    private var syncDatabase: URL { library.appendingPathComponent("Biome/sync/sync.db") }

    /// Platform code of iOS and iPadOS in Biome's DevicePeer table (macOS is 4, tvOS 5).
    private static let iOSPlatform: Int32 = 2

    func access() -> Access {
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: stream.path)
        } catch {
            return Self.isPermissionError(error) ? .needsFullDiskAccess : .notSharing
        }
        return devices().isEmpty ? .notSharing : .granted
    }

    /// iPhones and iPads with a folder of focus events, named as in Biome's device list. A
    /// folder for a device Biome knows to be a Mac or an Apple TV is left out.
    func devices() -> [Device] {
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: remote, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let peers = Self.peers(in: syncDatabase)
        return folders.compactMap { folder -> Device? in
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let id = folder.lastPathComponent
            guard let peer = peers[id] else {
                // Without a readable device list, assume a sharing iPhone rather than show nothing.
                return peers.isEmpty ? Device(id: id, name: "iPhone", folder: folder) : nil
            }
            let looksMobile = peer.name.localizedCaseInsensitiveContains("iPhone")
                || peer.name.localizedCaseInsensitiveContains("iPad")
            guard peer.platform == Self.iOSPlatform || looksMobile else { return nil }
            return Device(id: id, name: peer.name.isEmpty ? "iPhone" : peer.name, folder: folder)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Segment files in creation order. Their names are creation times in microseconds. Each
    /// signature comes from the file's records, as its size and date can miss new ones.
    func segments(of device: Device) -> [(url: URL, signature: String)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: device.folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return [] }
        return files.compactMap { url -> (UInt64, URL, String)? in
            guard let order = UInt64(url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            let contents = SEGBFile.fingerprint(ofFileAt: url).map { String($0, radix: 16) }
                ?? "\(Int(values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0))"
            return (order, url, "\(url.lastPathComponent):\(values.fileSize ?? 0):\(contents)")
        }
        .sorted { $0.0 < $1.0 }
        .map { ($0.1, $0.2) }
    }

    /// A summary of the device's files that changes whenever a file is added, grows or is rewritten.
    func signature(of segments: [(url: URL, signature: String)]) -> String {
        PhoneAppFocus.signature(ofFiles: segments.map(\.signature))
    }

    /// Every app session in the device's files. Unreadable files are skipped.
    func intervals(in segments: [(url: URL, signature: String)]) -> [PhoneAppFocus.Interval] {
        var transitions: [PhoneAppFocus.Transition] = []
        for segment in segments {
            guard let data = try? Data(contentsOf: segment.url, options: .mappedIfSafe) else { continue }
            transitions.append(contentsOf: PhoneAppFocus.transitions(inSegment: data))
        }
        return PhoneAppFocus.intervals(from: transitions)
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { return true }
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        return [error, underlying].contains { $0?.domain == NSPOSIXErrorDomain && ($0?.code == Int(EPERM) || $0?.code == Int(EACCES)) }
    }

    /// Device names and platforms by Biome device id. Opened immutable, so SQLite never touches
    /// the journal of a database Apple owns.
    private static func peers(in database: URL) -> [String: (name: String, platform: Int32)] {
        var components = URLComponents(url: database, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "mode", value: "ro"), URLQueryItem(name: "immutable", value: "1")]
        guard let uri = components?.url?.absoluteString else { return [:] }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let handle else {
            return [:]
        }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(handle, "SELECT device_identifier, name, platform FROM DevicePeer", -1, &query, nil) == SQLITE_OK,
              let query else { return [:] }
        var peers: [String: (name: String, platform: Int32)] = [:]
        while sqlite3_step(query) == SQLITE_ROW {
            guard let id = sqlite3_column_text(query, 0) else { continue }
            let name = sqlite3_column_text(query, 1).map { String(cString: $0) } ?? ""
            peers[String(cString: id)] = (name, sqlite3_column_int(query, 2))
        }
        return peers
    }
}
