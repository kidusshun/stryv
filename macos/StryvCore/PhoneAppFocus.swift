import Foundation

/// iPhone and iPad app use, as the Mac receives it from Screen Time's Share Across Devices.
///
/// Each device that shares has a folder of SEGB files under Biome's `App.InFocus/remote`. Every
/// written record is a protobuf event for one app gaining or losing focus:
///
/// * field 3 (varint): 1 when the app gained focus, 0 when it lost it
/// * field 4 (double): when, in seconds since 2001-01-01 UTC
/// * field 6 (string): the app's bundle identifier
///
/// Field numbers from nichtlegacy/screentime (MIT), which reads the same stream.
public enum PhoneAppFocus {
    public struct Transition: Equatable, Sendable {
        public let time: Date
        public let bundleIdentifier: String
        public let gainedFocus: Bool

        public init(time: Date, bundleIdentifier: String, gainedFocus: Bool) {
            self.time = time
            self.bundleIdentifier = bundleIdentifier
            self.gainedFocus = gainedFocus
        }
    }

    public struct Interval: Equatable, Sendable {
        public let bundleIdentifier: String
        public let start: Date
        public let end: Date
    }

    /// System screens and overlays that aren't app use, as Screen Time also leaves them out:
    /// the Home Screen and its folders, Control Center, and prompts such as Face ID or Apple Pay.
    public static let ignoredBundleIdentifiers: Set<String> = [
        "com.apple.springboard", "com.apple.PosterBoard", "com.apple.backboardd",
        "com.apple.control-center", "com.apple.CTNotifyUIService", "com.apple.LocalAuthenticationUIService",
        "com.apple.AuthenticationServicesUI", "com.apple.AppProtectionUIHost", "com.apple.ServicesPaymentAngel",
        "com.apple.sharing.airdropui", "com.apple.GameOverlayUI", "com.apple.ScreenshotServicesService",
        "com.apple.SleepLockScreen", "com.apple.CoreAuthUI",
    ]

    /// Bumped whenever the rules above or the files' signatures change, so already imported
    /// files are read again.
    public static let version = 3

    /// One signature for a device's files, from each file's own `name:size:fingerprint`. It starts
    /// with the parser's version, so a change in what Stryv reads makes every file new again.
    public static func signature(ofFiles files: [String]) -> String {
        (["v\(version)"] + files).joined(separator: "|")
    }

    /// The files to read since the import that saved `previous`, by position in `files`: from
    /// the first new or changed file to the end, and the file before it too. An app still open
    /// at the end of that file only closes in the next one, so it wasn't a session yet.
    public static func filesToRead(_ files: [String], since previous: String?) -> Range<Int> {
        let parts = previous.map { $0.components(separatedBy: "|") } ?? []
        guard parts.first == "v\(version)" else { return files.indices }
        let read = Set(parts.dropFirst())
        guard let first = files.firstIndex(where: { !read.contains($0) }) else { return files.endIndex..<files.endIndex }
        return max(first - 1, 0)..<files.endIndex
    }

    public static func isIgnored(_ bundleIdentifier: String) -> Bool {
        ignoredBundleIdentifiers.contains(bundleIdentifier) || bundleIdentifier.hasPrefix("com.apple.springboard.")
    }

    /// A stretch this long without another event most likely missed a lock or a lost focus.
    public static let longestInterval: TimeInterval = 4 * 60 * 60

    /// Every intact focus event in one SEGB file, in file order.
    public static func transitions(inSegment data: Data) -> [Transition] {
        SEGBFile.records(in: data).compactMap { $0.isLive ? transition(from: $0.data) : nil }
    }

    /// Decodes the fields Stryv needs from one event. Nil when the record isn't a focus event.
    public static func transition(from data: Data) -> Transition? {
        let bytes = [UInt8](data)
        var gained: UInt64?
        var time: Double?
        var bundle: String?
        var index = 0
        while index < bytes.count {
            guard let key = varint(bytes, &index) else { return nil }
            let field = key >> 3
            switch key & 7 {
            case 0:
                guard let value = varint(bytes, &index) else { return nil }
                if field == 3 { gained = value }
            case 1:
                guard let raw = bytes.uint64(at: index) else { return nil }
                if field == 4 { time = Double(bitPattern: raw) }
                index += 8
            case 2:
                guard let length = varint(bytes, &index), length <= UInt64(bytes.count - index) else { return nil }
                let end = index + Int(length)
                if field == 6 { bundle = String(bytes: bytes[index..<end], encoding: .utf8) }
                index = end
            case 5:
                guard index + 4 <= bytes.count else { return nil }
                index += 4
            default:
                return nil
            }
        }
        guard let bundle, !bundle.isEmpty, let time, time.isFinite else { return nil }
        return Transition(time: Date(timeIntervalSinceReferenceDate: time), bundleIdentifier: bundle, gainedFocus: gained == 1)
    }

    /// Turns focus events into app sessions. An app's session runs from when it gains focus
    /// until it loses it or another app gains it. A repeated gain keeps the first start.
    ///
    /// The session still open after the last event is left out until a later event closes it,
    /// so it's never saved with an end that would change. Home Screen time and stretches
    /// longer than `longestInterval` are left out.
    public static func intervals(from transitions: [Transition]) -> [Interval] {
        let ordered = transitions.enumerated()
            .sorted { $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time }
            .map(\.element)
        var current: (bundle: String, start: Date)?
        var intervals: [Interval] = []
        for event in ordered {
            if let open = current, open.bundle == event.bundleIdentifier, event.gainedFocus { continue }
            if let open = current, event.gainedFocus || open.bundle == event.bundleIdentifier {
                if event.time > open.start, event.time.timeIntervalSince(open.start) <= longestInterval,
                   !isIgnored(open.bundle) {
                    intervals.append(Interval(bundleIdentifier: open.bundle, start: open.start, end: event.time))
                }
                current = nil
            }
            if event.gainedFocus { current = (event.bundleIdentifier, event.time) }
        }
        return intervals
    }

    private static func varint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            index += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return value }
            shift += 7
        }
        return nil
    }
}
