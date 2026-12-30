import Foundation
import Testing
@testable import StryvCore

struct SpotifyLinkTests {
    static let id = "37i9dQZF1DWZeKCadgRdKQ"

    @Test(arguments: [
        "https://open.spotify.com/playlist/\(id)?si=7uKcJ2ahbcJsYXnO",
        "open.spotify.com/playlist/\(id)",
        " https://open.spotify.com/intl-de/playlist/\(id)/ ",
        "https://open.spotify.com/embed/playlist/\(id)",
        "https://open.spotify.com/user/someone/playlist/\(id)",
        "spotify:playlist:\(id)",
        "spotify:user:someone:playlist:\(id)",
    ])
    func parsesPlaylists(input: String) throws {
        let link = try #require(SpotifyLink(input))
        #expect(link.kind == .spotifyPlaylist)
        #expect(link.uri == "spotify:playlist:\(Self.id)")
    }

    @Test func parsesAlbumsAndSongs() throws {
        let album = try #require(SpotifyLink("https://open.spotify.com/album/4aawyAB9vmqN3uQ7FjRGTy"))
        #expect(album.kind == .spotifyAlbum)
        // A song's URI opens the song, not the album it can be linked from.
        let song = try #require(SpotifyLink("https://open.spotify.com/track/11dFghVXANMlKmJXsNCbNl?si=x"))
        #expect(song.kind == .spotifySong)
        #expect(song.uri == "spotify:track:11dFghVXANMlKmJXsNCbNl")
    }

    @Test(arguments: [
        ("https://open.spotify.com/episode/5GECHAql89dfTqWg1Q0mpD?si=e759e4b4d8d34e7d", FocusSource.Kind.spotifyEpisode, "spotify:episode:5GECHAql89dfTqWg1Q0mpD"),
        ("spotify:episode:5GECHAql89dfTqWg1Q0mpD", .spotifyEpisode, "spotify:episode:5GECHAql89dfTqWg1Q0mpD"),
        ("https://open.spotify.com/show/79CkJF3UJTHFV8Dse3Oy0P", .spotifyShow, "spotify:show:79CkJF3UJTHFV8Dse3Oy0P"),
    ])
    func parsesPodcasts(input: String, kind: FocusSource.Kind, uri: String) throws {
        let link = try #require(SpotifyLink(input))
        #expect(link.kind == kind)
        #expect(link.uri == uri)
    }

    @Test func keepsTheSongAnAlbumLinkPointsOut() throws {
        let link = try #require(SpotifyLink("https://open.spotify.com/album/4aawyAB9vmqN3uQ7FjRGTy?highlight=spotify:track:6OmhkSOpvYBokMKQxpIGx2"))
        #expect(link.kind == .spotifyAlbum)
        #expect(link.songLink?.kind == .spotifySong)
        #expect(link.songLink?.uri == "spotify:track:6OmhkSOpvYBokMKQxpIGx2")
        #expect(SpotifyLink("https://open.spotify.com/album/4aawyAB9vmqN3uQ7FjRGTy")?.songLink == nil)
    }

    @Test(arguments: [
        "",
        "focus music",
        id,
        "https://open.spotify.com/",
        "https://open.spotify.com/artist/6sFIWsNpZYqfjUpaCgueju",
        "https://open.spotify.com/playlist/short",
        "https://notspotify.com/playlist/\(id)",
        "https://youtube.com/playlist?list=PLm1EodmV4HIjT0EjDGKFsWU5vOidU2rtW",
    ])
    func rejectsOtherInput(input: String) {
        #expect(SpotifyLink(input) == nil)
    }

    @Test func leavesSpotifyLinksToSpotify() {
        #expect(YouTubeLink("https://open.spotify.com/playlist/\(Self.id)") == nil)
        #expect(YouTubeLink("spotify:playlist:\(Self.id)") == nil)
    }
}

struct SpotifySourceTests {
    @Test(arguments: [
        ("spotify:playlist:37i9dQZF1DWZeKCadgRdKQ", FocusSource.Kind.spotifyPlaylist, "/embed/playlist/37i9dQZF1DWZeKCadgRdKQ"),
        ("spotify:track:11dFghVXANMlKmJXsNCbNl", .spotifySong, "/embed/track/11dFghVXANMlKmJXsNCbNl"),
        ("spotify:episode:5GECHAql89dfTqWg1Q0mpD", .spotifyEpisode, "/embed/episode/5GECHAql89dfTqWg1Q0mpD"),
        ("spotify:show:79CkJF3UJTHFV8Dse3Oy0P", .spotifyShow, "/embed/show/79CkJF3UJTHFV8Dse3Oy0P"),
    ])
    func readsFromTheEmbedPage(id: String, kind: FocusSource.Kind, path: String) throws {
        let source = FocusSource(id: id, kind: kind, name: "")
        let url = try #require(source.pageURL)
        #expect(url.host == "open.spotify.com")
        #expect(url.path == path)
        #expect(source.isSpotify)
        #expect(source.isSingle == (kind == .spotifySong || kind == .spotifyEpisode))
    }

    @Test func readsTracks() throws {
        let html = """
        <html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"type":"playlist","title":"Deep & Focus","trackList":[
        {"uri":"spotify:track:2i6veFyjDIodH3hgpkwxK6","title":"The Present","subtitle":"Cherries,\u{a0}Daydreams","duration":136569,"isPlayable":true},
        {"uri":"spotify:track:51vxIDnFJOzotXLQTrwV29","title":"Gone","subtitle":"x","duration":1000,"isPlayable":false},
        {"uri":"spotify:track:6OmhkSOpvYBokMKQxpIGx2","title":"Long mix","duration":3725000}
        ]}}}}}}</script></html>
        """
        let page = try #require(SpotifyPage(html: html))
        #expect(page.title == "Deep & Focus")
        #expect(page.tracks == [
            FocusTrack(id: "spotify:track:2i6veFyjDIodH3hgpkwxK6", title: "The Present", artist: "Cherries, Daydreams", length: "2:16"),
            FocusTrack(id: "spotify:track:6OmhkSOpvYBokMKQxpIGx2", title: "Long mix", length: "1:02:05"),
        ])
    }

    @Test func aSongHasNoTrackList() throws {
        let html = #"<script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"title":"Cut To The Feeling"}}}}}}</script>"#
        let page = try #require(SpotifyPage(html: html))
        #expect(page.title == "Cut To The Feeling")
        #expect(page.tracks.isEmpty)
    }

    @Test func aPrivateOrMissingPlaylistHasNoPage() {
        #expect(SpotifyPage(html: #"<script id="__NEXT_DATA__">{"props":{"pageProps":{"status":404,"title":"Page not found"}}}</script>"#) == nil)
        #expect(SpotifyPage(html: "") == nil)
    }
}

struct SpotifySpeedTests {
    @Test(arguments: [
        ("Speed 1×", 1), ("Speed 1.2×", 1.2), ("Velocidade 1,5 ×", 1.5), ("Abiadura: 3.5×", 3.5), ("2 倍速度", 2),
    ])
    func readsSpotifysLabels(label: String, speed: Double) {
        #expect(SpotifySpeed.parse(label: label) == speed)
    }

    @Test(arguments: ["", "Change speed", "Speed", "Speed 12×", "Speed 9×", "Play 1.2× remix", "1920×1080"])
    func ignoresOtherLabels(label: String) {
        #expect(SpotifySpeed.parse(label: label) == nil)
    }

    @Test func labelsMatchSpotifys() {
        #expect(SpotifySpeed.choices.map(SpotifySpeed.label).prefix(4) == ["0.5×", "0.8×", "1×", "1.1×"])
        for speed in SpotifySpeed.choices { #expect(SpotifySpeed.parse(label: SpotifySpeed.label(speed)) == speed) }
    }
}
