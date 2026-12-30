import Foundation

/// The playback speeds Spotify offers for podcasts and audiobooks, and how it labels them.
public enum SpotifySpeed {
    /// The ones Stryv lists. Spotify takes every tenth from 0.5 to 3.5.
    public static let choices: [Double] = [0.5, 0.8, 1, 1.1, 1.2, 1.3, 1.5, 1.7, 2, 2.5, 3, 3.5]

    /// The speed in the label of Spotify's speed button or a choice in its menu, such as
    /// "Speed 1.2×". Nil for anything else. The words around the number depend on the language.
    public static func parse(label: String) -> Double? {
        guard let match = label.firstMatch(of: /(?:^|\s)(\d(?:[.,]\d{1,2})?)\s?(?:×$|倍)/) else { return nil }
        guard let speed = Double(match.1.replacingOccurrences(of: ",", with: ".")), (0.5...3.5).contains(speed) else { return nil }
        return speed
    }

    /// Like "1.2×".
    public static func label(_ speed: Double) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX"))))×"
    }
}
