import Foundation
import Testing
@testable import StryvCore

struct YouTubeLinkTests {
    static let playlist = "PLm1EodmV4HIjT0EjDGKFsWU5vOidU2rtW"

    @Test(arguments: [
        "https://youtube.com/playlist?list=\(playlist)&si=7uKcJ2ahbcJsYXnO",
        "youtube.com/playlist?list=\(playlist)",
        "https://music.youtube.com/playlist?list=\(playlist)",
        "https://www.youtube.com/watch?v=abc&list=\(playlist)",
        " \(playlist) ",
    ])
    func parsesPlaylists(input: String) throws {
        let link = try #require(YouTubeLink(input))
        #expect(link.playlistID == Self.playlist)
        #expect(link.videoID == nil)
    }

    @Test(arguments: [
        "https://www.youtube.com/watch?v=jNQXAC9IVRw",
        "https://www.youtube.com/watch?app=desktop&v=jNQXAC9IVRw&t=42s",
        "youtube.com/watch?v=jNQXAC9IVRw",
        "https://m.youtube.com/watch?v=jNQXAC9IVRw",
        "https://music.youtube.com/watch?v=jNQXAC9IVRw&si=abc",
        "https://youtu.be/jNQXAC9IVRw?si=7uKcJ2ahbcJsYXnO",
        "https://www.youtube.com/live/jNQXAC9IVRw?feature=share",
        "https://www.youtube.com/embed/jNQXAC9IVRw",
        "jNQXAC9IVRw",
        // Auto-generated mixes and personal lists fall back to the video.
        "https://www.youtube.com/watch?v=jNQXAC9IVRw&list=RDjNQXAC9IVRw&start_radio=1",
        "https://www.youtube.com/watch?v=jNQXAC9IVRw&list=WL&index=3",
    ])
    func parsesVideos(input: String) throws {
        let link = try #require(YouTubeLink(input))
        #expect(link.videoID == "jNQXAC9IVRw")
        #expect(link.playlistID == nil)
        #expect(!link.isShort)
    }

    @Test(arguments: [
        "https://www.youtube.com/shorts/4dF3TMITnkM",
        "https://youtube.com/shorts/4dF3TMITnkM?si=7uKcJ2ahbcJsYXnO",
        "m.youtube.com/shorts/4dF3TMITnkM/",
    ])
    func parsesShorts(input: String) throws {
        let link = try #require(YouTubeLink(input))
        #expect(link.videoID == "4dF3TMITnkM")
        #expect(link.isShort)
    }

    @Test func keepsBothTheVideoAndItsPlaylist() throws {
        let link = try #require(YouTubeLink("https://www.youtube.com/watch?v=jNQXAC9IVRw&list=\(Self.playlist)&index=2"))
        #expect(link.videoID == "jNQXAC9IVRw")
        #expect(link.playlistID == Self.playlist)
    }

    @Test(arguments: [
        "",
        "focus music",
        "https://youtube.com/watch?v=abc",
        "https://www.youtube.com/@somechannel",
        "https://www.youtube.com/shorts/",
        "https://www.youtube.com/playlist?list=WL",
        "https://vimeo.com/watch?v=jNQXAC9IVRw",
        "https://notyoutube.com/watch?v=jNQXAC9IVRw",
    ])
    func rejectsOtherInput(input: String) {
        #expect(YouTubeLink(input) == nil)
    }
}

struct FocusSourceTests {
    @Test func embedsThroughNoCookieHost() {
        let url = FocusSource(id: "PLm1EodmV4HIjT0EjDGKFsWU5vOidU2rtW", name: "x").embedURL
        #expect(url.host == "www.youtube-nocookie.com")
        #expect(url.absoluteString.contains("list=PLm1EodmV4HIjT0EjDGKFsWU5vOidU2rtW"))
        #expect(!url.absoluteString.contains("loop=1"))
    }

    @Test(arguments: [FocusSource.Kind.video, .short])
    func repeatsASingleVideo(kind: FocusSource.Kind) {
        let url = FocusSource(id: "jNQXAC9IVRw", kind: kind, name: "").embedURL
        #expect(url.host == "www.youtube-nocookie.com")
        #expect(url.path == "/embed/jNQXAC9IVRw")
        // YouTube only repeats a single video when it's also its own queue.
        #expect(url.absoluteString.contains("playlist=jNQXAC9IVRw&loop=1"))
    }

    @Test func readsPlaylistsSavedBeforeVideosWereSupported() throws {
        let saved = Data(#"[{"id":"PLLLbpwy-JBzA","name":"mine","videoIDs":["NHOFkcun06s"]},{"id":"PLAU5-CEOGjbuJmA2gmtvO0hsE3DK78NUX","name":"x"}]"#.utf8)
        let sources = try JSONDecoder().decode([FocusSource].self, from: saved)
        #expect(sources.map(\.kind) == [.playlist, .playlist])
        #expect(sources[0].tracks == [FocusTrack(id: "NHOFkcun06s")])
        #expect(sources[1].tracks.isEmpty)
    }

    @Test(arguments: [
        FocusSource(id: "4dF3TMITnkM", kind: .short, name: "clip"),
        FocusSource(id: "PLLLbpwy-JBzA", name: "mine", tracks: [FocusTrack(id: "NHOFkcun06s", title: "One", length: "30:02")], lastTrackID: "NHOFkcun06s"),
        FocusSource(id: "spotify:album:4aawyAB9vmqN3uQ7FjRGTy", kind: .spotifyAlbum, name: "a", tracks: [FocusTrack(id: "spotify:track:6OmhkSOpvYBokMKQxpIGx2", title: "One", artist: "Someone", length: "1:25")]),
    ])
    func savesAndRestores(source: FocusSource) throws {
        let data = try JSONEncoder().encode(source)
        #expect(try JSONDecoder().decode(FocusSource.self, from: data) == source)
    }
}

struct PlaylistQueueTests {
    @Test func playsCachedVideosAsAnExplicitQueue() throws {
        let playlist = FocusSource(id: "PLAU5-CEOGjbuJmA2gmtvO0hsE3DK78NUX", name: "x", tracks: [FocusTrack(id: "NHOFkcun06s"), FocusTrack(id: "IMerWLNDYxU")])
        let url = playlist.embedURL
        #expect(url.host == "www.youtube-nocookie.com")
        #expect(url.path == "/embed/NHOFkcun06s")
        #expect(url.absoluteString.contains("playlist=NHOFkcun06s,IMerWLNDYxU"))
    }

    @Test func picksUpAtTheLastTrack() {
        var playlist = FocusSource(id: "PLLLbpwy-JBzA", name: "x", tracks: [FocusTrack(id: "NHOFkcun06s"), FocusTrack(id: "IMerWLNDYxU")])
        playlist.lastTrackID = "IMerWLNDYxU"
        #expect(playlist.embedURL.path == "/embed/IMerWLNDYxU")
        #expect(playlist.embedURL.absoluteString.contains("playlist=NHOFkcun06s,IMerWLNDYxU"))

        // Gone from the playlist: start over.
        playlist.lastTrackID = "AAAAAAAAAAA"
        #expect(playlist.embedURL.path == "/embed/NHOFkcun06s")
    }

    @Test func readsTrackTitlesAndLengths() {
        let id = "PLAU5-CEOGjbuJmA2gmtvO0hsE3DK78NUX"
        let html = """
        <script>var ytInitialData = {"contents":[
        {"lockupViewModel":{"contentId":"AAAAAAAAAAA","contentImage":{"overlays":[{"badges":[{"thumbnailBadgeViewModel":{"text":"4K"}},{"thumbnailBadgeViewModel":{"text":"1:30:02"}}]}]},"metadata":{"lockupMetadataViewModel":{"title":{"content":"Deep \\"Focus\\" & more"}}},"tap":{"watchEndpoint":{"videoId":"AAAAAAAAAAA","playlistId":"\(id)","index":0}}}},
        {"lockupViewModel":{"contentId":"BBBBBBBBBBB","tap":{"watchEndpoint":{"videoId":"BBBBBBBBBBB","playlistId":"\(id)","index":1}}}}
        ]};</script>
        """
        #expect(YouTubePlaylistPage.tracks(in: html, playlistID: id) == [
            FocusTrack(id: "AAAAAAAAAAA", title: "Deep \"Focus\" & more", length: "1:30:02"),
            FocusTrack(id: "BBBBBBBBBBB"),
        ])
    }

    @Test func readsVideoIDsInPlaylistOrder() {
        let id = "PLAU5-CEOGjbuJmA2gmtvO0hsE3DK78NUX"
        let html = """
        <meta property="og:title" content="brain &amp; focus">
        "watchEndpoint":{"videoId":"BBBBBBBBBBB","playlistId":"\(id)","index":1}
        "watchEndpoint":{"videoId":"AAAAAAAAAAA","playlistId":"\(id)","index":0}
        "watchEndpoint":{"videoId":"BBBBBBBBBBB","playlistId":"\(id)","index":1}
        "watchEndpoint":{"videoId":"ZZZZZZZZZZZ","playlistId":"PLsomethingElse12345","index":0}
        "watchEndpoint":{"videoId":"CCCCCCCCCCC","playlistId":"\(id)","index":2}
        """
        #expect(YouTubePlaylistPage.videoIDs(in: html, playlistID: id) == ["AAAAAAAAAAA", "BBBBBBBBBBB", "CCCCCCCCCCC"])
        #expect(YouTubePlaylistPage.title(in: html) == "brain & focus")
    }
}
