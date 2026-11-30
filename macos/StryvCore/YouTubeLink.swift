import Foundation

/// What a pasted YouTube link points at. A link can name both a video and a playlist, such as
/// one copied while watching a playlist.
public struct YouTubeLink: Equatable, Sendable {
    public var videoID: String?
    public var isShort = false
    public var playlistID: String?

    /// Accepts links from youtube.com (videos, Shorts, live streams, playlists), youtu.be and
    /// YouTube Music, or a bare video or playlist ID. Nil when there's nothing playable in it.
    public init?(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isVideoID(trimmed) {
            videoID = trimmed
            return
        }
        if Self.isPlaylistID(trimmed) {
            playlistID = trimmed
            return
        }

        guard let components = URLComponents(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"),
              let host = components.host?.lowercased() else { return nil }
        func isHost(_ domain: String) -> Bool { host == domain || host.hasSuffix(".\(domain)") }
        func query(_ name: String) -> String? { components.queryItems?.first { $0.name == name }?.value }
        let path = components.path.split(separator: "/").map(String.init)

        var video: String?
        if isHost("youtu.be") {
            video = path.first
        } else if isHost("youtube.com") || isHost("youtube-nocookie.com") {
            switch path.first {
            case "shorts":
                video = path.dropFirst().first
                isShort = true
            case "live", "embed", "v":
                video = path.dropFirst().first
            default:
                video = query("v")
            }
        } else {
            return nil
        }
        videoID = video.flatMap { Self.isVideoID($0) ? $0 : nil }
        playlistID = query("list").flatMap { Self.isPlaylistID($0) && !Self.isMix($0) ? $0 : nil }
        if videoID == nil { isShort = false }
        if videoID == nil, playlistID == nil { return nil }
    }

    static func isVideoID(_ id: String) -> Bool {
        id.count == 11 && hasIDCharacters(id)
    }

    /// Longer than a video ID, so the two can't be confused. Personal lists (WL, LL) are too
    /// short to match, and they can't play outside YouTube anyway.
    static func isPlaylistID(_ id: String) -> Bool {
        (12...64).contains(id.count) && hasIDCharacters(id)
    }

    /// Mixes YouTube generates for one viewer have no public track list. (RDCLAK lists are
    /// YouTube Music's own published playlists.)
    private static func isMix(_ id: String) -> Bool {
        id.hasPrefix("RD") && !id.hasPrefix("RDCLAK")
    }

    private static func hasIDCharacters(_ id: String) -> Bool {
        id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
