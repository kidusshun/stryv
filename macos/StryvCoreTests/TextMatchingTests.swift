import Foundation
import Testing
@testable import StryvCore

/// The fast paths must agree with Foundation on everything they take over.
struct TextMatchingTests {
    private static let texts = [
        "", "a", "Zen", "zen", "ZEN Browser", "GitHub: pull request #3", "app.zen-browser.zen", "[x]", "{X}", "@`",
        "Café", "CAFÉ", "cafe\u{301}", "straße", "STRASSE", "İstanbul", "\u{212A}elvin", "日本語", "🎧 Music", " padded ", "\u{A0}x\u{A0}",
    ]

    @Test(arguments: texts) func matchesLikeFoundation(text: String) {
        for other in Self.texts {
            #expect(text.equalsIgnoringCase(other) == (text.caseInsensitiveCompare(other) == .orderedSame), "\(text) = \(other)")
            #expect(text.containsIgnoringCase(other) == text.localizedCaseInsensitiveContains(other), "\(text) has \(other)")
        }
    }

    @Test(arguments: texts) func trimsLikeFoundation(text: String) {
        for padded in [text, " \(text)", "\(text)\n", "\t\(text) \n"] {
            #expect(padded.trimmed == padded.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Test(arguments: ["github.com", "docs.github.com", "a-b.co", "localhost", "-a.com", "a-.com", "a..com", ".com", "x.c", "1.2.3.4", "a_b.com"])
    func normalizesAHostTheSameHoweverItIsWritten(host: String) {
        // Only the plain spelling takes the fast path.
        #expect(DomainRules.normalize(host) == DomainRules.normalize("https://\(host)/"))
        #expect(DomainRules.normalize(host) == DomainRules.normalize(" \(host.uppercased()) "))
    }
}
