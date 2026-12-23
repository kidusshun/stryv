import Foundation

/// Reads Apple's SEGB segment files, the format Biome streams are stored in.
///
/// Two versions exist. Version 2 (current systems) starts with "SEGB", then the record count
/// and a creation time. Records follow from byte 32, each an 8-byte header (CRC-32, unknown)
/// before its data. A trailer at the end of the file holds one 16-byte entry per record:
/// where the record ends (from byte 32), its state, and a time. Version 1 (older systems) has
/// a 56-byte header with "SEGB" at byte 52 and the end of data at byte 0. Its records follow,
/// each a 32-byte header (length, state, two times, CRC-32, unknown) before data aligned to 8 bytes.
///
/// Layout from CCL Forensics' ccl-segb (MIT) and Cellebrite's notes on the format. The reader
/// never trusts an offset: anything out of bounds ends the file quietly.
public enum SEGBFile {
    public struct Record: Equatable, Sendable {
        public enum State: Int32, Sendable {
            case written = 1
            case deleted = 3
            case empty = 4
        }

        public let state: State
        public let data: Data
        public let checksumMatches: Bool

        /// A record that still holds its data and is intact.
        public var isLive: Bool { state == .written && checksumMatches }
    }

    private static let magic = Data("SEGB".utf8)

    public static func records(in data: Data) -> [Record] {
        let bytes = [UInt8](data)
        if bytes.count >= 56, Data(bytes[52..<56]) == magic { return version1(bytes) }
        if bytes.count >= 32, Data(bytes[0..<4]) == magic { return version2(bytes) }
        return []
    }

    /// A number that changes whenever a file gains, loses or rewrites a record, read from its
    /// header and trailer only. Biome fills a file of a fixed size in place, and can leave its
    /// modification date days behind, so neither shows that new records arrived. Nil when the
    /// file can't be read or isn't a SEGB file.
    public static func fingerprint(ofFileAt url: URL) -> UInt32? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 56), let size = try? file.seekToEnd() else { return nil }
        let bytes = [UInt8](header)
        // Version 1 keeps the end of its data in the header, which moves with every record.
        if bytes.count >= 56, Data(bytes[52..<56]) == magic { return CRC32.checksum(header) }
        guard bytes.count >= 32, Data(bytes[0..<4]) == magic, let count = bytes.int32(at: 4), count >= 0 else { return nil }
        let trailerLength = UInt64(count) * 16
        guard trailerLength <= size - 32, (try? file.seek(toOffset: size - trailerLength)) != nil,
              let trailer = try? file.readToEnd() ?? Data() else { return CRC32.checksum(Data(bytes[0..<32])) }
        return CRC32.checksum(Data(bytes[0..<32]) + trailer)
    }

    // MARK: Version 2

    private static func version2(_ bytes: [UInt8]) -> [Record] {
        let headerLength = 32
        let trailerEntryLength = 16
        guard let count = bytes.int32(at: 4), count > 0,
              case let trailerLength = Int(count) * trailerEntryLength,
              trailerLength <= bytes.count - headerLength else { return [] }

        struct Entry { let end: Int; let state: Record.State }
        var entries: [Entry] = []
        let trailerStart = bytes.count - trailerLength
        for index in 0..<Int(count) {
            let offset = trailerStart + index * trailerEntryLength
            guard let end = bytes.int32(at: offset), let rawState = bytes.int32(at: offset + 4),
                  let state = Record.State(rawValue: rawState) else { continue }  // unused slot
            entries.append(Entry(end: Int(end), state: state))
        }
        entries.sort { $0.end < $1.end }

        var records: [Record] = []
        var position = headerLength
        var previous: (end: Int, record: Record)?
        for entry in entries {
            if entry.state == .empty { continue }
            // A record written and later marked deleted can appear twice for one data region.
            if let previous, previous.end == entry.end {
                records.append(Record(state: entry.state, data: previous.record.data,
                                      checksumMatches: previous.record.checksumMatches))
                continue
            }
            let end = entry.end + headerLength
            // A stale entry can point into a region a newer record already reused.
            guard end - position >= 8 else { continue }
            guard end <= trailerStart, let storedCRC = bytes.uint32(at: position) else { break }
            let payload = Data(bytes[(position + 8)..<end])
            let record = Record(state: entry.state, data: payload, checksumMatches: CRC32.checksum(payload) == storedCRC)
            records.append(record)
            previous = (entry.end, record)
            position = end
            if entry.end % 4 != 0 { position += 4 - entry.end % 4 }
        }
        return records
    }

    // MARK: Version 1

    private static func version1(_ bytes: [UInt8]) -> [Record] {
        let headerLength = 56
        let recordHeaderLength = 32
        guard let endOfData = bytes.uint32(at: 0) else { return [] }
        let limit = min(Int(endOfData), bytes.count)
        var records: [Record] = []
        var position = headerLength
        while position + recordHeaderLength <= limit {
            guard let length = bytes.int32(at: position), length >= 0,
                  let rawState = bytes.int32(at: position + 4),
                  let storedCRC = bytes.uint32(at: position + 24) else { break }
            let start = position + recordHeaderLength
            let end = start + Int(length)
            guard end <= bytes.count else { break }
            let payload = Data(bytes[start..<end])
            if let state = Record.State(rawValue: rawState) {
                records.append(Record(state: state, data: payload, checksumMatches: CRC32.checksum(payload) == storedCRC))
            }
            position = end
            if position % 8 != 0 { position += 8 - position % 8 }
        }
        return records
    }
}

/// CRC-32 as zlib computes it (IEEE 802.3, reflected).
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

extension [UInt8] {
    func uint32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return UInt32(self[offset]) | UInt32(self[offset + 1]) << 8 | UInt32(self[offset + 2]) << 16
            | UInt32(self[offset + 3]) << 24
    }

    func int32(at offset: Int) -> Int32? {
        uint32(at: offset).map { Int32(bitPattern: $0) }
    }

    func uint64(at offset: Int) -> UInt64? {
        guard let low = uint32(at: offset), let high = uint32(at: offset + 4) else { return nil }
        return UInt64(low) | UInt64(high) << 32
    }
}
