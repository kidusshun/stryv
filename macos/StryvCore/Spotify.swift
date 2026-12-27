import Foundation

/// What a pasted Spotify link points at.
public struct SpotifyLink: Equatable, Sendable {
    public var kind: FocusSource.Kind
    /// Like "spotify:playlist:37i9dQZF1DWZeKCadgRdKQ".
    public var uri: String
    /// The song an album link points out, such as one copied after opening a song.
    public var songURI: String?

    /// Accepts playlist, album, song, podcast and episode links from open.spotify.com, and
    /// Spotify URIs. Nil when there's nothing playable in it.
    public init?(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts: [String]
        var highlight: String?
        if trimmed.lowercased().hasPrefix("spotify:") {
            parts = trimmed.split(separator: ":").dropFirst().map(String.init)
        } else {
            guard let components = URLComponents(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"),
                  let host = components.host?.lowercased(),
                  host == "open.spotify.com" || host == "play.spotify.com" else { return nil }
            parts = components.path.split(separator: "/").map(String.init)
            highlight = components.queryItems?.first { $0.name == "highlight" }?.value
        }
        // The type and ID come last. Links can have a language, "embed" or a user before them.
        guard parts.count >= 2, Self.isID(parts[parts.count - 1]) else { return nil }
        let type = parts[parts.count - 2].lowercased()
        switch type {
        case "playlist": kind = .spotifyPlaylist
        case "album": kind = .spotifyAlbum
        case "track": kind = .spotifySong
        case "show": kind = .spotifyShow
        case "episode": kind = .spotifyEpisode
        default: return nil
        }
        uri = "spotify:\(type):\(parts[parts.count - 1])"
        if kind == .spotifyAlbum, let highlight, let song = SpotifyLink(highlight), song.kind == .spotifySong {
            songURI = song.uri
        }
    }

    /// The link to just its song, when it has one.
    public var songLink: SpotifyLink? { songURI.flatMap { SpotifyLink($0) } }

    /// The page of Spotify's embedded player. It lists the tracks without signing in.
    var embedURL: URL? {
        let parts = uri.split(separator: ":")
        return URL(string: "https://open.spotify.com/embed/\(parts[1])/\(parts[2])")
    }

    private static func isID(_ id: String) -> Bool {
        id.count == 22 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

/// Reads the page of Spotify's embedded player (open.spotify.com/embed/…).
public struct SpotifyPage: Equatable, Sendable {
    public var title: String
    /// In order, up to the first 100. Empty for a single song or episode.
    public var tracks: [FocusTrack]

    /// Nil when the page has no such item, or it isn't available in your region. Private
    /// playlists have none.
    public init?(html: String) {
        guard let marker = html.range(of: #"<script id="__NEXT_DATA__""#),
              let start = html.range(of: ">", range: marker.upperBound..<html.endIndex),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let page = try? JSONDecoder().decode(Page.self, from: Data(html[start.upperBound..<end.lowerBound].utf8))
        else { return nil }
        let entity = page.props.pageProps.state.data.entity
        title = entity.title
        tracks = (entity.trackList ?? []).filter { $0.isPlayable ?? true }.map { track in
            FocusTrack(
                id: track.uri,
                title: track.title,
                // Artists are separated by a comma and a non-breaking space.
                artist: track.subtitle?.replacingOccurrences(of: "\u{a0}", with: " "),
                length: track.duration.map { Self.length(milliseconds: $0) }
            )
        }
    }

    private static func length(milliseconds: Double) -> String {
        let seconds = Int(milliseconds / 1000)
        let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
            : String(format: "%d:%02d", minutes, seconds % 60)
    }

    private struct Page: Decodable {
        struct Props: Decodable { var pageProps: PageProps }
        struct PageProps: Decodable { var state: State }
        struct State: Decodable { var data: Contents }
        struct Contents: Decodable { var entity: Entity }
        struct Entity: Decodable {
            var title: String
            var trackList: [Track]?
        }
        struct Track: Decodable {
            var uri: String
            var title: String?
            var subtitle: String?
            var duration: Double?
            var isPlayable: Bool?
        }
        var props: Props
    }
}
