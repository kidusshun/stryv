import Foundation

/// One video in a playlist.
public struct FocusTrack: Codable, Hashable, Identifiable, Sendable {
    /// The YouTube video ID.
    public var id: String
    public var title: String?
    /// As YouTube shows it, like "30:02".
    public var length: String?

    public init(id: String, title: String? = nil, length: String? = nil) {
        self.id = id
        self.title = title
        self.length = length
    }
}

/// Something to play while focusing: a YouTube playlist, or a single video or Short.
public struct FocusSource: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case playlist
        case video
        case short
    }

    /// The YouTube playlist ID (the `list=` value) or video ID.
    public var id: String
    public var kind: Kind
    /// Empty for a video until its title is known.
    public var name: String
    /// A playlist's tracks in order, read from its YouTube page and cached. Playing these
    /// as an explicit queue works even when YouTube's playlist embed refuses the list, and
    /// while youtube.com itself is blocked.
    public var tracks: [FocusTrack]
    /// The playlist track that played last, where it picks up next time.
    public var lastTrackID: String?

    public init(id: String, kind: Kind = .playlist, name: String, tracks: [FocusTrack] = [], lastTrackID: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.tracks = tracks
        self.lastTrackID = lastTrackID
    }

    private enum LegacyKeys: String, CodingKey {
        case videoIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        // Sources saved before single videos were supported have no kind.
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .playlist
        name = try container.decode(String.self, forKey: .name)
        lastTrackID = try container.decodeIfPresent(String.self, forKey: .lastTrackID)
        if let saved = try container.decodeIfPresent([FocusTrack].self, forKey: .tracks) {
            tracks = saved
        } else {
            // Saved before track titles were kept.
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            tracks = (try legacy.decodeIfPresent([String].self, forKey: .videoIDs) ?? []).map { FocusTrack(id: $0) }
        }
    }

    public var isSingleVideo: Bool { kind != .playlist }

    public var kindName: String {
        switch kind {
        case .playlist: "Playlist"
        case .video: "Video"
        case .short: "Short"
        }
    }

    public var displayName: String {
        name.isEmpty ? kindName : name
    }

    /// Played through YouTube's privacy-enhanced embed host, which keeps working while
    /// youtube.com itself is blocked.
    public var embedURL: URL {
        let queue = isSingleVideo ? [id] : tracks.map(\.id)
        let start = queue.first { $0 == lastTrackID } ?? queue.first
        var components: URLComponents
        if let start {
            components = URLComponents(string: "https://www.youtube-nocookie.com/embed/\(start)")!
            components.queryItems = [URLQueryItem(name: "playlist", value: queue.joined(separator: ","))]
        } else {
            components = URLComponents(string: "https://www.youtube-nocookie.com/embed/videoseries")!
            components.queryItems = [URLQueryItem(name: "list", value: id)]
        }
        if isSingleVideo {
            // Repeats, instead of ending on YouTube's grid of suggested videos.
            components.queryItems!.append(URLQueryItem(name: "loop", value: "1"))
        }
        components.queryItems! += [
            URLQueryItem(name: "rel", value: "0"),
            URLQueryItem(name: "playsinline", value: "1"),
        ]
        return components.url!
    }

    /// The playlist's page, which lists its tracks. A single video has none.
    public var playlistPageURL: URL? {
        isSingleVideo ? nil : URL(string: "https://www.youtube.com/playlist?list=\(id)")
    }
}

/// Reads a YouTube playlist page (youtube.com/playlist?list=…).
public enum YouTubePlaylistPage {
    /// The playlist's tracks in playlist order (the first 100 the page includes). Titles and
    /// lengths are missing if YouTube changes how the page stores them.
    public static func tracks(in html: String, playlistID: String) -> [FocusTrack] {
        let details = trackDetails(in: html)
        return videoIDs(in: html, playlistID: playlistID).map { details[$0] ?? FocusTrack(id: $0) }
    }

    static func videoIDs(in html: String, playlistID: String) -> [String] {
        let escapedID = NSRegularExpression.escapedPattern(for: playlistID)
        let pattern = #""watchEndpoint":\{"videoId":"([A-Za-z0-9_-]{11})","playlistId":""# + escapedID + #"","index":(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = html as NSString
        var byIndex: [Int: String] = [:]
        for match in regex.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            guard let index = Int(text.substring(with: match.range(at: 2))) else { continue }
            if byIndex[index] == nil {
                byIndex[index] = text.substring(with: match.range(at: 1))
            }
        }
        var seen = Set<String>()
        return byIndex.keys.sorted().compactMap { byIndex[$0] }.filter { seen.insert($0).inserted }
    }

    /// Titles and lengths by video ID, from the page's embedded data.
    private static func trackDetails(in html: String) -> [String: FocusTrack] {
        guard let start = html.range(of: "var ytInitialData = "),
              let end = html.range(of: ";</script>", range: start.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8))
        else { return [:] }
        var details: [String: FocusTrack] = [:]
        for case let item as [String: Any] in values(forKey: "lockupViewModel", in: root) {
            guard let id = item["contentId"] as? String,
                  let metadata = (item["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any],
                  let title = (metadata["title"] as? [String: Any])?["content"] as? String else { continue }
            let length = values(forKey: "thumbnailBadgeViewModel", in: item)
                .compactMap { ($0 as? [String: Any])?["text"] as? String }
                .first { $0.wholeMatch(of: /\d+(:\d\d)+/) != nil }
            details[id] = FocusTrack(id: id, title: title, length: length)
        }
        return details
    }

    private static func values(forKey key: String, in json: Any) -> [Any] {
        switch json {
        case let object as [String: Any]:
            object.flatMap { $0.key == key ? [$0.value] : values(forKey: key, in: $0.value) }
        case let array as [Any]:
            array.flatMap { values(forKey: key, in: $0) }
        default:
            []
        }
    }

    /// The playlist's title from the page's Open Graph tag.
    public static func title(in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<meta property="og:title" content="([^"]*)""#),
              let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length))
        else { return nil }
        let title = (html as NSString).substring(with: match.range(at: 1))
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
        return title.isEmpty ? nil : title
    }
}
