import Foundation

/// Case-insensitive matching for rules. Tracking runs every rule on every visit, and nearly
/// all app names and identifiers are plain ASCII, so those are compared byte by byte. Any
/// other text goes through Foundation, with the same result.
extension String {
    func equalsIgnoringCase(_ other: String) -> Bool {
        if let result = Self.comparingASCII(self, other, { left, right in
            left.count == right.count && zip(left, right).allSatisfy { $0.asciiLowercased == $1.asciiLowercased }
        }) { return result }
        return caseInsensitiveCompare(other) == .orderedSame
    }

    /// As `localizedCaseInsensitiveContains`.
    func containsIgnoringCase(_ pattern: String) -> Bool {
        if !Self.hasSpecialCasing, !pattern.isEmpty,
           let result = Self.comparingASCII(self, pattern, { text, pattern in
               guard text.count >= pattern.count else { return false }
               let first = pattern[0].asciiLowercased
               for start in 0...(text.count - pattern.count) where text[start].asciiLowercased == first {
                   var offset = 1
                   while offset < pattern.count, text[start + offset].asciiLowercased == pattern[offset].asciiLowercased {
                       offset += 1
                   }
                   if offset == pattern.count { return true }
               }
               return false
           }) { return result }
        return localizedCaseInsensitiveContains(pattern)
    }

    /// Without whitespace at either end. Returns the same string when there is none.
    var trimmed: String {
        guard let first = utf8.first, let last = utf8.last else { return self }
        let visible: ClosedRange<UInt8> = 0x21...0x7E
        if visible.contains(first), visible.contains(last) { return self }
        return trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Languages where "I" and "i" aren't the same letter in two cases.
    private static let hasSpecialCasing = ["tr", "az", "lt"].contains(Locale.current.language.languageCode?.identifier ?? "")

    /// Runs `body` on both strings' bytes, or returns nil when either isn't ASCII.
    private static func comparingASCII(
        _ left: String, _ right: String, _ body: (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> Bool
    ) -> Bool? {
        var left = left, right = right
        return left.withUTF8 { left in
            right.withUTF8 { right in
                guard left.allSatisfy({ $0 < 0x80 }), right.allSatisfy({ $0 < 0x80 }) else { return nil }
                return body(left, right)
            }
        }
    }
}

private extension UInt8 {
    var asciiLowercased: UInt8 { (0x41...0x5A).contains(self) ? self | 0x20 : self }
}
