import Foundation
import Testing
@testable import StryvCore

/// Builds focus events and SEGB files the way Apple writes them.
enum SEGBFixture {
    static func event(_ bundle: String, at seconds: Double, gained: Bool) -> Data {
        var bytes: [UInt8] = []
        bytes += [0x08, 0x2A]  // field 1, varint 42: a field Stryv ignores
        bytes += [0x18, gained ? 1 : 0]  // field 3, varint
        bytes.append(0x21)  // field 4, double
        withUnsafeBytes(of: seconds.bitPattern.littleEndian) { bytes += $0 }
        bytes.append(0x32)  // field 6, length-delimited
        let utf8 = Array(bundle.utf8)
        bytes.append(UInt8(utf8.count))
        bytes += utf8
        bytes += [0x3D, 1, 2, 3, 4]  // field 7, fixed32: ignored
        return Data(bytes)
    }

    static func le32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    static func le64(_ value: Double) -> [UInt8] { withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) } }

    /// A version 2 file. `states` defaults to written; `corrupt` breaks a record's checksum.
    static func version2(_ payloads: [Data], states: [Int32]? = nil, corrupt: Set<Int> = [], unusedSlots: Int = 0) -> Data {
        var body: [UInt8] = []
        var trailer: [UInt8] = []
        for (index, payload) in payloads.enumerated() {
            let crc = CRC32.checksum(payload) ^ (corrupt.contains(index) ? 1 : 0)
            body += le32(crc) + le32(0) + payload
            trailer += le32(UInt32(body.count)) + le32(UInt32(bitPattern: states?[index] ?? 1)) + le64(0)
            while body.count % 4 != 0 { body.append(0) }
        }
        for _ in 0..<unusedSlots { trailer += [UInt8](repeating: 0, count: 16) }
        let header = Array("SEGB".utf8) + le32(UInt32(payloads.count + unusedSlots)) + le64(700_000_000)
            + [UInt8](repeating: 0, count: 16)
        return Data(header + body + trailer)
    }

    static func version1(_ payloads: [Data], states: [Int32]? = nil) -> Data {
        var bytes = [UInt8](repeating: 0, count: 56)
        bytes.replaceSubrange(52..<56, with: Array("SEGB".utf8))
        for (index, payload) in payloads.enumerated() {
            bytes += le32(UInt32(payload.count)) + le32(UInt32(bitPattern: states?[index] ?? 1)) + le64(0) + le64(0)
                + le32(CRC32.checksum(payload)) + le32(0) + payload
            while bytes.count % 8 != 0 { bytes.append(0) }
        }
        bytes.replaceSubrange(0..<4, with: le32(UInt32(bytes.count)))
        return Data(bytes)
    }
}

struct SEGBFileTests {
    @Test func crcMatchesZlib() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data()) == 0)
    }

    @Test func readsVersion2RecordsWithStatesAndChecksums() {
        let payloads = [Data("one".utf8), Data("second!".utf8), Data("third".utf8), Data("four".utf8)]
        let file = SEGBFixture.version2(payloads, states: [1, 3, 1, 1], corrupt: [2], unusedSlots: 2)
        let records = SEGBFile.records(in: file)
        #expect(records.map(\.data) == payloads)
        #expect(records.map(\.state) == [.written, .deleted, .written, .written])
        #expect(records.map(\.isLive) == [true, false, false, true])
    }

    @Test func readsVersion1Records() {
        let payloads = [Data("abc".utf8), Data("a longer record".utf8)]
        let records = SEGBFile.records(in: SEGBFixture.version1(payloads, states: [1, 3]))
        #expect(records.map(\.data) == payloads)
        #expect(records.map(\.isLive) == [true, false])
    }

    /// Biome fills a file of a fixed size in place, so its size and date can stay the same.
    @Test func fingerprintNoticesRecordsAddedWithoutAChangeOfSizeOrDate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        func fingerprint(_ file: Data) throws -> UInt32? {
            try file.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            return SEGBFile.fingerprint(ofFileAt: url)
        }
        func padded(_ payloads: [Data], states: [Int32]? = nil) -> Data {
            let file = SEGBFixture.version2(payloads, states: states)
            let trailer = payloads.count * 16
            return file.dropLast(trailer) + Data(count: 4096 - file.count) + file.suffix(trailer)
        }
        let one = [Data("one".utf8)], two = one + [Data("two".utf8)]
        #expect(padded(one).count == padded(two).count)
        #expect(SEGBFile.records(in: padded(two)).map(\.data) == two)

        let first = try #require(try fingerprint(padded(one)))
        #expect(try fingerprint(padded(one)) == first)
        #expect(try fingerprint(padded(two)) != first)
        #expect(try fingerprint(padded(one, states: [3])) != first)
        #expect(try fingerprint(SEGBFixture.version1(one)) != fingerprint(SEGBFixture.version1(two)))
        #expect(try fingerprint(Data("not a segment file".utf8)) == nil)
        #expect(SEGBFile.fingerprint(ofFileAt: url.appendingPathExtension("missing")) == nil)
    }

    @Test func ignoresDamagedOrForeignFiles() {
        #expect(SEGBFile.records(in: Data()).isEmpty)
        #expect(SEGBFile.records(in: Data("not a segment file at all, really not".utf8)).isEmpty)
        var file = [UInt8](SEGBFixture.version2([Data("one".utf8), Data("two".utf8)]))
        // A record count far larger than the file.
        file.replaceSubrange(4..<8, with: SEGBFixture.le32(0x7FFF_FFFF))
        #expect(SEGBFile.records(in: Data(file)).isEmpty)
        // A truncated file keeps none of its broken records.
        let truncated = SEGBFixture.version1([Data("abc".utf8)]).dropLast(6)
        #expect(SEGBFile.records(in: Data(truncated)).isEmpty)
    }
}

struct PhoneAppFocusTests {
    private func gain(_ bundle: String, _ seconds: Double) -> PhoneAppFocus.Transition {
        .init(time: Date(timeIntervalSinceReferenceDate: seconds), bundleIdentifier: bundle, gainedFocus: true)
    }

    private func loss(_ bundle: String, _ seconds: Double) -> PhoneAppFocus.Transition {
        .init(time: Date(timeIntervalSinceReferenceDate: seconds), bundleIdentifier: bundle, gainedFocus: false)
    }

    private func spans(_ intervals: [PhoneAppFocus.Interval]) -> [String] {
        intervals.map {
            "\($0.bundleIdentifier) \(Int($0.start.timeIntervalSinceReferenceDate))-\(Int($0.end.timeIntervalSinceReferenceDate))"
        }
    }

    @Test func decodesFocusEventsFromASegment() throws {
        let file = SEGBFixture.version2([
            SEGBFixture.event("com.burbn.instagram", at: 1_000.5, gained: true),
            Data([0xFF, 0xFF]),  // not a focus event
            SEGBFixture.event("com.burbn.instagram", at: 1_090, gained: false),
        ])
        let transitions = PhoneAppFocus.transitions(inSegment: file)
        #expect(transitions == [
            gain("com.burbn.instagram", 1_000.5),
            loss("com.burbn.instagram", 1_090),
        ])
    }

    @Test func rejectsRecordsWithoutABundleOrTime() {
        #expect(PhoneAppFocus.transition(from: Data([0x18, 0x01])) == nil)
        #expect(PhoneAppFocus.transition(from: Data([0x32, 0x09, 0x61])) == nil)  // length past the end
        #expect(PhoneAppFocus.transition(from: Data([0x0B])) == nil)  // a wire type it can't skip
    }

    @Test func stitchesSessionsFromGainsAndLosses() {
        let intervals = PhoneAppFocus.intervals(from: [
            gain("a", 100), gain("a", 110),  // a repeated gain keeps the first start
            gain("b", 160),  // another app's gain ends the first
            loss("b", 200),
            loss("c", 210),  // a loss with nothing open is ignored
            gain("c", 300), loss("c", 300),  // no time: left out
            gain("d", 400),  // still open: left out until something closes it
        ])
        #expect(spans(intervals) == ["a 100-160", "b 160-200"])
    }

    @Test func sortsEventsAcrossSegmentsAndLeavesOutSystemScreensAndRunaways() {
        let intervals = PhoneAppFocus.intervals(from: [
            gain("b", 500), loss("b", 520),
            gain("a", 100), gain("com.apple.springboard", 130), gain("a", 140), loss("a", 150),
            gain("a", 160), gain("com.apple.springboard.home-screen-open-folder", 170), gain("com.apple.control-center", 175),
            gain("a", 180), loss("a", 190),
            gain("night", 1_000), gain("morning", 1_000 + PhoneAppFocus.longestInterval + 1), loss("morning", 20_000),
        ])
        #expect(spans(intervals) == ["a 100-130", "a 140-150", "a 160-170", "a 180-190", "b 500-520", "morning 15401-20000"])
    }

    @Test func readsOnlyNewFilesAndTheOneBefore() {
        let files = ["1:10:5", "2:10:6", "3:10:7"]
        let previous = PhoneAppFocus.signature(ofFiles: files)
        #expect(previous == "v\(PhoneAppFocus.version)|1:10:5|2:10:6|3:10:7")
        // Nothing changed, or an old file was removed.
        #expect(PhoneAppFocus.filesToRead(files, since: previous).isEmpty)
        #expect(PhoneAppFocus.filesToRead(Array(files.dropFirst()), since: previous).isEmpty)
        // The last file grew, or a new file came after it.
        #expect(PhoneAppFocus.filesToRead(["1:10:5", "2:10:6", "3:20:9"], since: previous) == 1..<3)
        #expect(PhoneAppFocus.filesToRead(files + ["4:10:8"], since: previous) == 2..<4)
        #expect(PhoneAppFocus.filesToRead(["1:30:9", "2:10:6", "3:10:7"], since: previous) == 0..<3)
        // Never imported, or imported by another version of the parser.
        #expect(PhoneAppFocus.filesToRead(files, since: nil) == 0..<3)
        #expect(PhoneAppFocus.filesToRead(files, since: "v1|1:10:5|2:10:6|3:10:7") == 0..<3)
    }

    @Test func aSessionAcrossFilesClosesWhenReadFromTheFileBefore() {
        // "a" is still open at the end of the first file, so the first import had no session for it.
        let first = [gain("a", 100)]
        let second = [loss("a", 160), gain("b", 170), loss("b", 180)]
        #expect(spans(PhoneAppFocus.intervals(from: first)).isEmpty)
        #expect(spans(PhoneAppFocus.intervals(from: first + second)) == ["a 100-160", "b 170-180"])
    }
}

struct ActivityDevicesTests {
    private let base = Date(timeIntervalSinceReferenceDate: 10_000)
    private let work = ActivityCategory(id: "work", name: "Work", colorHex: "#95B99B")
    private let fun = ActivityCategory(id: "fun", name: "Fun", colorHex: "#E59893")

    private func session(
        _ id: String, _ from: Double, _ to: Double, _ device: ActivityDeviceKind,
        isBreak: Bool = false, bundleID: String? = nil
    ) -> ActivitySession {
        ActivitySession(
            id: id, startedAt: base.addingTimeInterval(from), endedAt: base.addingTimeInterval(to),
            activity: isBreak ? .idle : ActivityIdentity(appName: id, bundleIdentifier: bundleID ?? "b.\(id)"),
            category: device == .phone ? fun : work, device: device
        )
    }

    private func describe(_ sessions: [ActivitySession]) -> [String] {
        sessions.map {
            "\($0.id)/\($0.recordID) \(Int($0.startedAt.timeIntervalSince(base)))-\(Int($0.endedAt.timeIntervalSince(base)))"
        }
    }

    @Test func phoneTimeTakesTheOverlapAndSplitsMacVisits() {
        let sessions = [
            session("xcode", 0, 600, .mac),
            session("ig", 100, 200, .phone),
            session("tiktok", 180, 300, .phone),  // overlaps the previous phone session
            session("x", 400, 450, .phone),
            session("mail", 700, 800, .mac),  // no overlap: untouched
            session("away", 450, 900, .mac, isBreak: true),  // breaks stay as they are
        ]
        let counted = ActivityDevices.countingOverlapOnce(sessions)
        #expect(describe(counted) == [
            "xcode#1/xcode 0-100", "xcode#2/xcode 300-400", "xcode/xcode 450-600",
            "ig/ig 100-200", "tiktok/tiktok 180-300", "x/x 400-450",
            "mail/mail 700-800", "away/away 450-900",
        ])
        let active = counted.filter { !$0.isBreak }
        let total = ActivityDay(date: base, sessions: active).totals.reduce(0) { $0 + $1.seconds }
        // 600 on the Mac and 220 of phone time that overlaps it (plus 20 counted twice on the phone).
        #expect(total == 100 + 100 + 150 + 100 + 120 + 50 + 100)
    }

    @Test func aMacVisitInsidePhoneUseDisappears() {
        let counted = ActivityDevices.countingOverlapOnce([session("finder", 50, 60, .mac), session("ig", 0, 100, .phone)])
        #expect(describe(counted) == ["ig/ig 0-100"])
    }

    @Test func filtersByDevice() {
        let sessions = [session("xcode", 0, 600, .mac), session("ig", 100, 200, .phone)]
        #expect(ActivityDeviceFilter.mac.sessions(sessions).map(\.id) == ["xcode"])
        #expect(ActivityDeviceFilter.phone.sessions(sessions).map(\.id) == ["ig"])
        #expect(ActivityDeviceFilter.all.sessions(sessions).map(\.id) == ["xcode#1", "xcode", "ig"])
        #expect(ActivityDeviceFilter.all.sessions([session("xcode", 0, 600, .mac)]).map(\.id) == ["xcode"])
    }

    @Test func mirroringCountsAsMacTimeAcrossDeviceFilters() {
        let sessions = [
            session("xcode", 0, 100, .mac),
            session("mirroring", 100, 200, .mac, bundleID: "com.apple.ScreenContinuity"),
            session("ig", 50, 250, .phone),
            session("mail", 150, 200, .phone),
        ]
        #expect(describe(ActivityDeviceFilter.mac.sessions(sessions)) == [
            "xcode/xcode 0-100", "mirroring/mirroring 100-200",
        ])
        #expect(describe(ActivityDeviceFilter.phone.sessions(sessions)) == [
            "ig#1/ig 50-100", "ig/ig 200-250",
        ])
        #expect(describe(ActivityDeviceFilter.all.sessions(sessions)) == [
            "xcode/xcode 0-50", "mirroring/mirroring 100-200", "ig#1/ig 50-100", "ig/ig 200-250",
        ])
    }

    @Test func weekClippingKeepsTheDeviceAndVisit() throws {
        let start = Calendar.current.startOfDay(for: base)
        let interval = try #require(Calendar.current.dateInterval(of: .weekOfYear, for: start))
        let visit = ActivitySession(
            id: "piece", startedAt: interval.start.addingTimeInterval(-60), endedAt: interval.start.addingTimeInterval(60),
            activity: ActivityIdentity(appName: "Instagram", bundleIdentifier: "com.burbn.instagram"),
            category: fun, device: .phone, recordID: "visit"
        )
        let week = ActivityWeek(interval: interval, sessions: [visit], asOf: interval.end)
        let clipped = try #require(week.usage.apps.first?.sessions.first)
        #expect(clipped.device == .phone)
        #expect(clipped.recordID == "visit")
        #expect(clipped.endedAt.timeIntervalSince(clipped.startedAt) == 60)
    }
}

struct PhoneAppsTests {
    @Test func namesKnownAppsAndGuessesTheRest() {
        #expect(PhoneApps.name(for: "com.zhiliaoapp.musically") == "TikTok")
        #expect(PhoneApps.name(for: "com.apple.MobileSMS") == "Messages")
        #expect(PhoneApps.name(for: "com.example.PhotoBooth") == "Photo Booth")
        #expect(PhoneApps.name(for: "com.example.photo-booth") == "Photo Booth")
        #expect(PhoneApps.name(for: "com.example.weather.ios") == "Weather")
        #expect(PhoneApps.name(for: "com.example.ABCReader") == "ABC Reader")
        #expect(PhoneApps.name(for: "single") == "Single")
    }

    @Test func starterRulesSkipRemovedCategories() {
        let categories = ActivityDefaults.categories.filter { $0.id != "entertainment" }
        let rules = PhoneApps.starterRules(categories: categories, browsingCategoryID: "browsing")
        #expect(!rules.contains { $0.categoryID == "entertainment" })
        #expect(rules.contains { $0.pattern == "com.apple.MobileSMS" && $0.categoryID == "communication" })
        #expect(rules.last?.pattern == "com.apple.mobilesafari")
        #expect(PhoneApps.starterRules(categories: categories, browsingCategoryID: nil).allSatisfy {
            $0.pattern != "com.apple.mobilesafari"
        })
        let classified = ActivityClassifier.categoryID(
            for: ActivityIdentity(appName: "Messages", bundleIdentifier: "com.apple.MobileSMS"), at: Date(),
            rules: rules, intent: nil, browsingCategoryID: "browsing"
        )
        #expect(classified == "communication")
    }
}
