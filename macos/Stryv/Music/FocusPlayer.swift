import AppKit
import StryvCore
import WebKit

/// Focus music. The YouTube embed player lives for the whole app session in an invisible
/// window, so music keeps playing when the popover closes. Stryv's own buttons drive it
/// through its JavaScript API. In video mode the same web view moves into the popover;
/// moving it doesn't interrupt playback.
///
/// The player page comes from youtube-nocookie.com, which keeps working while youtube.com is
/// blocked.
///
/// Spotify sources play in the Spotify app instead, driven by the same buttons (see SpotifyApp).
@MainActor
final class FocusPlayer: NSObject, ObservableObject {
    static let defaultSources = [
        FocusSource(id: "PLm1EodmV4HIjT0EjDGKFsWU5vOidU2rtW", name: "Deep Focus"),
        FocusSource(id: "PLAU5-CEOGjbuJmA2gmtvO0hsE3DK78NUX", name: "brain.fm"),
        FocusSource(id: "PLLLbpwy-JBzA", name: "alex shouting at me"),
    ]

    /// Until its name is known. Spotify's page doesn't give it where podcasts aren't available.
    private static let unnamedPodcast = "New podcast"

    enum PlaybackState: Equatable {
        case loading
        case ready
        case playing
        case paused
        case buffering
        case failed(String)
    }

    @Published private(set) var sources: [FocusSource] {
        didSet { saveSources() }
    }
    @Published private(set) var selectedID: String?
    @Published private(set) var state: PlaybackState = .loading
    @Published private(set) var trackTitle: String?
    /// Known for Spotify tracks.
    @Published private(set) var trackArtist: String?
    /// The YouTube video ID or Spotify track URI.
    @Published private(set) var trackID: String?
    /// Nil when Spotify plays a track that isn't among those Stryv knows.
    @Published private(set) var trackIndex: Int? = 0
    /// The track IDs the player is working through, in order.
    @Published private(set) var queue: [String] = []
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    /// Known once the video's first frame loads; until then, Shorts are assumed portrait.
    @Published private var isPortraitVideo: Bool?
    /// 0...100. Remembered, and re-applied on every track so YouTube never resets it.
    @Published var volume: Double {
        didSet {
            UserDefaults.standard.set(volume, forKey: Keys.volume)
            applyVolume()
        }
    }

    /// Show the video in the popover instead of playing audio only. Remembered.
    @Published var showsVideo: Bool {
        didSet {
            UserDefaults.standard.set(showsVideo, forKey: Keys.showsVideo)
            if showsVideo != oldValue { applyVideoQuality() }
        }
    }

    /// Why the speed of a podcast can't be changed now.
    enum SpeedProblem {
        case needsAccessibility, needsRestart, unavailable
    }

    /// Of a podcast in Spotify. Nil until it's known.
    @Published private(set) var speed: Double?
    @Published private(set) var speedProblem: SpeedProblem?

    private let webView: WKWebView
    private let hostWindow: NSWindow
    private let hostContainer = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
    private var refreshedTrackLists = Set<String>()
    private var loadGeneration = 0
    private var currentNavigation: WKNavigation?
    private var retryCount = 0
    /// True from choosing a source until its page replaces the old one, whose last messages
    /// would otherwise be taken for the new source's.
    private var isAwaitingPage = true
    private var mediaKeyMonitors: [Any] = []

    private let spotify = SpotifyApp()
    private let speedControl = SpotifySpeedControl()
    /// Chosen but not set yet: Spotify has to have the podcast loaded first.
    private var wantedSpeed: Double?
    private var speedTask: Task<Void, Never>?
    @Published private var spotifyArtworkURL: URL?
    /// Whether Spotify has the selected source loaded, so play resumes it instead of starting it.
    private var isLoadedInSpotify = false
    private var isStartingSpotify = false
    /// Called with true when Spotify is about to come to the front for a moment, and with false
    /// once that's over.
    var onSpotifyTakingFocus: ((Bool) -> Void)?
    private var spotifyKeeper: BackgroundKeeper?
    private var keeperRelease: Task<Void, Never>?
    private var isSendingVolume = false
    /// Spotify's own repeat setting, put back after a song that Stryv repeats.
    private var spotifyRepeatingBefore: Bool?
    /// When `position` was last known. Spotify reports it only when something changes.
    private var positionDate = Date()
    private var positionTicker: Timer?

    private enum Keys {
        // Named for when only playlists were supported; renaming would lose saved sources.
        static let sources = "focusPlaylists"
        static let selected = "focusPlaylistSelected"
        static let volume = "focusVolume"
        static let showsVideo = "focusShowsVideo"
        static let seeded = "focusSeededPlaylists"
    }

    override init() {
        let defaults = UserDefaults.standard
        var loaded = Self.defaultSources
        if let data = defaults.data(forKey: Keys.sources),
           let saved = try? JSONDecoder().decode([FocusSource].self, from: data) {
            loaded = saved
        }
        // Add built-in sources once; if you remove one, it stays removed.
        var seeded = Set(defaults.stringArray(forKey: Keys.seeded) ?? loaded.map(\.id))
        for source in Self.defaultSources where !seeded.contains(source.id) {
            if !loaded.contains(where: { $0.id == source.id }) { loaded.append(source) }
            seeded.insert(source.id)
        }
        defaults.set(Array(seeded), forKey: Keys.seeded)
        sources = loaded
        showsVideo = defaults.bool(forKey: Keys.showsVideo)
        let savedSelection = defaults.string(forKey: Keys.selected)
        selectedID = loaded.contains(where: { $0.id == savedSelection }) ? savedSelection : loaded.first?.id
        volume = defaults.object(forKey: Keys.volume) as? Double ?? 40

        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 270), configuration: configuration)

        // An invisible, click-through window far off screen keeps the player alive.
        hostWindow = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 480, height: 270),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hostWindow.alphaValue = 0
        hostWindow.ignoresMouseEvents = true
        hostWindow.isReleasedWhenClosed = false
        hostWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hostWindow.contentView = hostContainer
        webView.autoresizingMask = [.width, .height]
        webView.frame = hostContainer.bounds
        hostContainer.addSubview(webView)

        super.init()
        spotify.onChange = { [weak self] in self?.receive($0) }
        configuration.userContentController.add(WeakScriptHandler(self), name: "stryvPlayer")
        webView.navigationDelegate = self
        hostWindow.orderFrontRegardless()
        watchMediaKeys()
        loadSelected()

        // Cache every playlist's tracks while youtube.com is reachable, so switching
        // playlists still works later during a block. Single videos need no track list.
        Task { [weak self] in
            guard let self else { return }
            for source in self.sources where !source.isSingle && source.id != self.selectedID && source.needsTrackDetails {
                await self.refreshTrackList(for: source.id)
            }
        }
    }

    var selectedSource: FocusSource? {
        sources.first { $0.id == selectedID }
    }

    /// The player's queue with the titles and lengths Stryv knows. Empty for a single video.
    var tracks: [FocusTrack] {
        guard let source = selectedSource, !source.isSingle else { return [] }
        let known = Dictionary(source.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return queue.map { known[$0] ?? FocusTrack(id: $0) }
    }

    var showsPortrait: Bool {
        isPortraitVideo ?? (selectedSource?.kind == .short)
    }

    var isPlaying: Bool { state == .playing || state == .buffering }

    var playsInSpotify: Bool { selectedSource?.isSpotify == true }

    var artworkURL: URL? {
        if playsInSpotify { return spotifyArtworkURL }
        return trackID.flatMap { URL(string: "https://i.ytimg.com/vi/\($0)/mqdefault.jpg") }
    }

    // MARK: - Controls

    func togglePlayback() {
        guard playsInSpotify else {
            run(isPlaying ? "p.pauseVideo()" : "p.playVideo()")
            return
        }
        if isPlaying {
            sendToSpotify(.pause)
        } else if isLoadedInSpotify {
            sendToSpotify(.play)
        } else {
            startSpotify(track: selectedSource?.startTrack?.id)
        }
    }

    func nextTrack() {
        guard playsInSpotify else {
            run("p.nextVideo()")
            return
        }
        if isLoadedInSpotify {
            sendToSpotify(.next)
        } else if !queue.isEmpty {
            playTrack(at: ((trackIndex ?? -1) + 1) % queue.count)
        }
    }

    func previousTrack() {
        // Like a music app: restart the track unless it just began.
        let restarts = position > 3 || selectedSource?.isSingle == true
        guard playsInSpotify else {
            run(restarts ? "p.seekTo(0, true)" : "p.previousVideo()")
            return
        }
        if isLoadedInSpotify {
            sendToSpotify(restarts ? .seek(0) : .previous)
            if restarts { setPosition(0) }
        } else if let trackIndex, trackIndex > 0 {
            playTrack(at: trackIndex - 1)
        }
    }

    /// Plays the track at a position in the queue.
    func playTrack(at index: Int) {
        guard queue.indices.contains(index) else { return }
        if playsInSpotify {
            startSpotify(track: queue[index])
        } else {
            run("p.playVideoAt(\(index))")
        }
    }

    func seek(to fraction: Double) {
        guard duration > 0 else { return }
        let seconds = max(0, min(duration, fraction * duration))
        setPosition(seconds)
        if playsInSpotify {
            sendToSpotify(.seek(seconds))
        } else {
            run("p.seekTo(\(seconds), true)")
        }
    }

    // MARK: - Speed

    /// Spotify changes the speed of podcasts only, not of music.
    var canChangeSpeed: Bool {
        guard let source = selectedSource, source.isSpotify else { return false }
        return source.kind == .spotifyShow || source.kind == .spotifyEpisode || isEpisode
    }

    private var isEpisode: Bool { trackID?.hasPrefix("spotify:episode:") == true }

    func setSpeed(_ speed: Double) {
        wantedSpeed = speed
        self.speed = speed
        updateSpeed()
    }

    /// Spotify only lets Stryv reach its speed button when Stryv opened it.
    func restartSpotifyForSpeed() {
        guard playsInSpotify, !isStartingSpotify else { return }
        let generation = loadGeneration
        let track = trackID
        isStartingSpotify = true
        state = .loading
        speedProblem = nil
        Task {
            do {
                try await spotify.quit()
                guard generation == loadGeneration else { return }
                isStartingSpotify = false
                isLoadedInSpotify = false
                startSpotify(track: track == selectedID ? nil : track)
            } catch {
                guard generation == loadGeneration else { return }
                isStartingSpotify = false
                showSpotifyFailure(error)
            }
        }
    }

    /// Sets the chosen speed, or reads the current one.
    private func updateSpeed() {
        guard isLoadedInSpotify, isEpisode, !isStartingSpotify else { return }
        speedTask?.cancel()
        let generation = loadGeneration
        speedTask = Task {
            // Spotify's window can take a moment to show the podcast's controls.
            for attempt in 0..<6 {
                guard !Task.isCancelled, generation == loadGeneration else { return }
                // Changing the speed shows Spotify off screen for a moment, which the keeper would undo.
                while wantedSpeed != nil, spotifyKeeper != nil, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let wanted = wantedSpeed
                do {
                    let shown = if let wanted { try await speedControl.set(wanted) } else { try await speedControl.speed() }
                    guard !Task.isCancelled, generation == loadGeneration else { return }
                    wantedSpeed = nil
                    speedProblem = nil
                    if speed != shown || wanted != nil {
                        speed = shown
                        // The position moves on at another pace from here.
                        syncWithSpotify()
                    }
                    return
                } catch SpotifySpeedControl.Failure.notAllowed {
                    return failSpeed(.needsAccessibility, generation: generation)
                } catch SpotifySpeedControl.Failure.noWindow {
                    // Reading isn't worth opening the window for.
                    guard wanted != nil else { return }
                    if attempt == 0 {
                        keepSpotifyInBackground()
                        try? await spotify.openWindow()
                        stopKeepingSpotifyInBackground(generation: generation)
                    }
                } catch {
                    if attempt == 5 {
                        let needsRestart = if case SpotifySpeedControl.Failure.needsRestart = error { true } else { false }
                        return failSpeed(needsRestart ? .needsRestart : .unavailable, generation: generation)
                    }
                }
                try? await Task.sleep(for: .milliseconds(700))
            }
            failSpeed(.unavailable, generation: generation)
        }
    }

    private func failSpeed(_ problem: SpeedProblem, generation: Int) {
        guard !Task.isCancelled, generation == loadGeneration else { return }
        speedProblem = problem
        // A restart is about to make the choice possible.
        if problem != .needsRestart { wantedSpeed = nil }
        speed = nil
    }

    // MARK: - Sources

    func select(_ sourceID: String) {
        guard sourceID != selectedID else { return }
        leaveSpotify()
        selectedID = sourceID
        UserDefaults.standard.set(sourceID, forKey: Keys.selected)
        loadSelected()
    }

    /// Adds a playlist, video or Short and selects it. Without a name, its YouTube title is
    /// used once known. When the link has both a video and a playlist, `videoOnly` decides.
    func add(_ link: YouTubeLink, name: String, videoOnly: Bool) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let playlistID = link.playlistID, !(videoOnly && link.videoID != nil) {
            if !sources.contains(where: { $0.id == playlistID }) {
                sources.append(FocusSource(id: playlistID, name: name.isEmpty ? "New playlist" : name))
            }
            refreshedTrackLists.remove(playlistID)
            select(playlistID)
            if name.isEmpty {
                Task { await refreshTrackList(for: playlistID, renameFromTitle: true) }
            }
        } else if let videoID = link.videoID {
            if !sources.contains(where: { $0.id == videoID }) {
                sources.append(FocusSource(id: videoID, kind: link.isShort ? .short : .video, name: name))
            }
            select(videoID)
        }
    }

    /// Adds what a Spotify link points at and selects it. Without a name, its title is used once
    /// known.
    func add(_ link: SpotifyLink, name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sources.contains(where: { $0.id == link.uri }) {
            let placeholder = switch link.kind {
            case .spotifyAlbum: "New album"
            case .spotifySong, .spotifyEpisode: ""
            case .spotifyShow: Self.unnamedPodcast
            default: "New playlist"
            }
            sources.append(FocusSource(id: link.uri, kind: link.kind, name: name.isEmpty ? placeholder : name))
            if name.isEmpty {
                Task { await refreshTrackList(for: link.uri, renameFromTitle: true) }
            }
        }
        select(link.uri)
    }

    func removeSelected() {
        guard let selectedID else { return }
        leaveSpotify()
        sources.removeAll { $0.id == selectedID }
        self.selectedID = nil
        if let first = sources.first?.id {
            select(first)
        } else {
            UserDefaults.standard.removeObject(forKey: Keys.selected)
            loadSelected()
        }
    }

    func reload() {
        if let selectedID { refreshedTrackLists.remove(selectedID) }
        let retriesSpotify: Bool
        if playsInSpotify, case .failed = state { retriesSpotify = true } else { retriesSpotify = false }
        loadSelected()
        if retriesSpotify { startSpotify(track: selectedSource?.startTrack?.id) }
    }

    // MARK: - Video mode

    /// Moves the player into a view in the popover. Playback continues uninterrupted.
    func showVideo(in container: NSView) {
        guard webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        container.addSubview(webView)
    }

    /// Moves the player back to its invisible window (audio-only).
    func hideVideo(from container: NSView) {
        guard webView.superview === container else { return }
        webView.removeFromSuperview()
        webView.frame = hostContainer.bounds
        hostContainer.addSubview(webView)
    }

    // MARK: - Track lists

    /// Reads the source's tracks from its YouTube or Spotify page and caches them. Fails quietly
    /// (for example while youtube.com is blocked, or for a private playlist); the cached list is
    /// used instead, or YouTube's own playlist embed.
    private func refreshTrackList(for sourceID: String, renameFromTitle: Bool = false) async {
        guard let source = sources.first(where: { $0.id == sourceID }), let pageURL = source.pageURL else { return }
        var request = URLRequest(url: pageURL, timeoutInterval: 8)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8) else { return }
        refreshedTrackLists.insert(sourceID)
        let isSpotify = source.isSpotify
        let (title, tracks) = await Task.detached { () -> (String?, [FocusTrack]) in
            if isSpotify {
                let page = SpotifyPage(html: html)
                return (page?.title, page?.tracks ?? [])
            }
            return (YouTubePlaylistPage.title(in: html), YouTubePlaylistPage.tracks(in: html, playlistID: sourceID))
        }.value
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        if !tracks.isEmpty, sources[index].tracks != tracks {
            sources[index].tracks = tracks
        }
        if renameFromTitle || sources[index].name.isEmpty, let title {
            sources[index].name = title
        }
    }

    private func saveSources() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: Keys.sources)
        }
    }

    // MARK: - Media keys

    /// The media keys (play/pause, next, previous) reach the player through WebKit's media
    /// process, not through Stryv. About 15 seconds after the music pauses, macOS suspends
    /// the hidden page, and WebKit queues the key's command until something wakes the page.
    /// So whenever a media key is pressed, wake the page with an empty script call, and the
    /// queued command runs. Waking it again a moment later covers a command that arrives
    /// after the key event.
    private func watchMediaKeys() {
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard Self.isMediaKey(event) else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wakePage()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.wakePage() }
            }
        }
        // The global monitor sees keys while another app is in front; the local one, while
        // Stryv is (for example with the popover open).
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined, handler: handle) {
            mediaKeyMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .systemDefined, handler: { event in
            handle(event)
            return event
        }) {
            mediaKeyMonitors.append(local)
        }
    }

    /// Play/pause, next, previous, fast-forward or rewind, pressed or released.
    private nonisolated static func isMediaKey(_ event: NSEvent) -> Bool {
        // Media keys arrive as system-defined events of subtype 8 (auxiliary control
        // buttons), with the key code in the upper half of data1.
        guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }
        let keyCode = (event.data1 & 0xFFFF_0000) >> 16
        return (16...20).contains(keyCode)
    }

    private func wakePage() {
        webView.evaluateJavaScript("0", completionHandler: nil)
    }

    // MARK: - Player plumbing

    private func loadSelected() {
        state = .loading
        trackTitle = nil
        trackArtist = nil
        trackID = nil
        position = 0
        duration = 0
        trackIndex = 0
        queue = []
        isAwaitingPage = true
        isPortraitVideo = nil
        spotifyArtworkURL = nil
        isLoadedInSpotify = false
        isStartingSpotify = false
        speedTask?.cancel()
        speed = nil
        speedProblem = nil
        wantedSpeed = nil
        updatePositionTicker()
        loadGeneration += 1
        retryCount = 0
        let generation = loadGeneration
        guard let source = selectedSource, !source.isSpotify else {
            // Stops YouTube. A late failure of its page mustn't count against what's selected now.
            currentNavigation = nil
            webView.loadHTMLString("<html></html>", baseURL: nil)
            if selectedSource != nil { loadSpotify() }
            return
        }
        if source.isSingle || refreshedTrackLists.contains(source.id) {
            loadPlayer(for: source)
            return
        }
        // Get a fresh track list first when there isn't one yet; otherwise play the cached
        // one right away and refresh it in the background for next time.
        let hasCache = !source.tracks.isEmpty
        if hasCache { loadPlayer(for: source) }
        Task {
            await refreshTrackList(for: source.id)
            guard !hasCache, generation == loadGeneration, let current = selectedSource else { return }
            loadPlayer(for: current)
        }
    }

    private func loadPlayer(for source: FocusSource) {
        var components = URLComponents(url: source.embedURL, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "enablejsapi", value: "1")]
        var request = URLRequest(url: components.url!)
        // YouTube refuses embeds that don't come from a web page.
        request.setValue("https://stryv.app/", forHTTPHeaderField: "Referer")
        currentNavigation = webView.load(request)
    }

    /// Retry delays after a failed load (network hiccups), before showing an error.
    private static let retryDelays: [TimeInterval] = [2, 5, 10]

    fileprivate func navigationCommitted(_ navigation: WKNavigation?) {
        if navigation === currentNavigation { isAwaitingPage = false }
    }

    fileprivate func navigationFinished(_ navigation: WKNavigation?) {
        if navigation === currentNavigation { retryCount = 0 }
    }

    fileprivate func navigationFailed(_ navigation: WKNavigation?, error: Error) {
        // Only the latest load counts. Switching sources cancels the previous load, and
        // that cancellation (or any other stale failure) must not mark the new one failed.
        guard navigation === currentNavigation else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return } // interrupted by policy change

        guard retryCount < Self.retryDelays.count else {
            state = .failed("Couldn't load the player. Check your connection and try again.")
            return
        }
        let delay = Self.retryDelays[retryCount]
        retryCount += 1
        state = .loading
        let generation = loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == self.loadGeneration, let source = self.selectedSource else { return }
            self.loadPlayer(for: source)
        }
    }

    private func run(_ command: String) {
        let script = "(() => { const p = document.getElementById('movie_player'); if (p && p.playVideo) { \(command); } })()"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    /// Whether the popover is open. The position is reported once a second only then: the
    /// hidden popover would otherwise redraw for nothing every second.
    var isDisplayed = false {
        didSet {
            guard isDisplayed != oldValue else { return }
            applyProgressReporting()
            updatePositionTicker()
            // Catches up with whatever was done in Spotify itself.
            if isDisplayed {
                syncWithSpotify()
                // It can have been changed in Spotify, or access given.
                if wantedSpeed == nil || speedProblem != nil { updateSpeed() }
            }
        }
    }

    private func applyProgressReporting() {
        let script = "window.stryvReportsProgress = \(isDisplayed); if (\(isDisplayed) && window.stryvPost) window.stryvPost();"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func applyVolume() {
        guard !playsInSpotify else {
            applySpotifyVolume()
            return
        }
        run("p.unMute(); p.setVolume(\(Int(volume.rounded())))")
    }

    /// Nobody sees the picture in audio mode, so fetch the smallest one (144p) to save data.
    /// YouTube keeps the same audio quality. The page holds this setting across tracks.
    private func applyVideoQuality() {
        run("window.stryvSetQuality && window.stryvSetQuality('\(showsVideo ? "auto" : "tiny")')")
    }

    fileprivate func receive(_ body: Any) {
        guard !isAwaitingPage, let message = body as? [String: Any] else { return }
        if let error = message["error"] as? Int {
            state = .failed(error == 150 || error == 101
                ? unplayableMessage
                : "YouTube couldn't play this track (error \(error)).")
            return
        }
        // YouTube reports a private or missing video only this way, without an error event.
        // In a playlist it's just one track, and the player skips it.
        if message["unplayable"] as? Bool == true, selectedSource?.isSingle == true {
            state = .failed(unplayableMessage)
            return
        }
        let previousTrackID = trackID
        let wasPlaying = state == .playing
        if let title = message["title"] as? String, !title.isEmpty { trackTitle = title }
        if let id = message["videoId"] as? String, id.count == 11 { trackID = id }
        if let time = message["time"] as? Double { position = time }
        if let total = message["duration"] as? Double { duration = total }
        if let index = message["index"] as? Int { trackIndex = index }
        if let list = message["list"] as? [String], list != queue { queue = list }
        if let portrait = message["portrait"] as? Bool, portrait != isPortraitVideo { isPortraitVideo = portrait }
        rememberTrack()
        if let playerState = message["state"] as? Int {
            switch playerState {
            case 1: state = .playing
            case 2: state = .paused
            case 3: state = .buffering
            case -1, 0, 5: state = .ready
            default: break
            }
        }
        // YouTube resets volume per track, so re-apply ours when the player is ready, the
        // track changes, or playback starts.
        if message["ready"] as? Bool == true || trackID != previousTrackID || (!wasPlaying && state == .playing) {
            applyVolume()
        }
        if message["ready"] as? Bool == true {
            applyVideoQuality()
            applyProgressReporting()
        }
    }

    private var unplayableMessage: String {
        switch selectedSource?.kind {
        case .video: "This video can't be played outside YouTube. It may be private, or its owner turned that off."
        case .short: "This Short can't be played outside YouTube. It may be private, or its owner turned that off."
        default: "This playlist can't be played outside YouTube. Make sure it's Public or Unlisted."
        }
    }

    /// Keeps the playing track's place in its playlist, and its title if it wasn't known. The
    /// player knows titles even while youtube.com is blocked.
    private func rememberTrack() {
        guard let trackID, let sourceIndex = sources.firstIndex(where: { $0.id == selectedID }) else { return }
        var source = sources[sourceIndex]
        if source.isSingle {
            if source.id == trackID, source.name.isEmpty, let trackTitle { source.name = trackTitle }
        } else if queue.contains(trackID) {
            source.lastTrackID = trackID
            if let trackTitle, let index = source.tracks.firstIndex(where: { $0.id == trackID }), source.tracks[index].title == nil {
                source.tracks[index].title = trackTitle
            }
        }
        if source != sources[sourceIndex] { sources[sourceIndex] = source }
    }

    // MARK: - Spotify

    /// Shows what would play, without starting anything, like YouTube's player does.
    private func loadSpotify() {
        state = .ready
        cueSpotifyTrack()
        syncWithSpotify()
        guard let source = selectedSource, !refreshedTrackLists.contains(source.id) else { return }
        let generation = loadGeneration
        Task {
            await refreshTrackList(for: source.id)
            guard generation == loadGeneration else { return }
            if isLoadedInSpotify || isStartingSpotify {
                queue = selectedSource?.tracks.map(\.id) ?? []
                trackIndex = trackID.flatMap { queue.firstIndex(of: $0) }
            } else {
                cueSpotifyTrack()
                syncWithSpotify()
            }
        }
    }

    private func cueSpotifyTrack() {
        guard let source = selectedSource else { return }
        let track = source.startTrack
        queue = source.tracks.map(\.id)
        trackID = track?.id
        trackIndex = track.flatMap { queue.firstIndex(of: $0.id) }
        trackTitle = track?.title ?? (source.name.isEmpty ? nil : source.name)
        trackArtist = track?.artist
    }

    /// Starts the selected source in Spotify, opening the app in the background if needed.
    private func startSpotify(track: String?) {
        guard let source = selectedSource, !isStartingSpotify else { return }
        let generation = loadGeneration
        isStartingSpotify = true
        state = .loading
        Task {
            do {
                try await spotify.prepare()
                guard generation == loadGeneration else { return }
                let before = try await spotify.nowPlaying()
                try await spotify.send(.setVolume(Int(volume.rounded())))
                keepSpotifyInBackground()
                defer { stopKeepingSpotifyInBackground(generation: generation) }
                try await spotify.start(track: track, context: source.id)
                let started = try await waitForSpotify(toPlay: track ?? source.id, after: before, generation: generation)
                guard generation == loadGeneration else {
                    // Another source was chosen meanwhile, and Spotify would play over it.
                    if !isStartingSpotify, !isLoadedInSpotify { try? await spotify.send(.pause) }
                    return
                }
                isStartingSpotify = false
                guard let started else {
                    state = .failed("Spotify didn't start playing this. Try it in the Spotify app: you may be offline or signed out, or it may not be available in your country.")
                    return
                }
                isLoadedInSpotify = true
                receive(started)
                if source.kind == .spotifySong, spotifyRepeatingBefore == nil {
                    // Repeats like a single video does, instead of going on to similar songs.
                    // Nobody wants a podcast episode to start over.
                    spotifyRepeatingBefore = await spotify.isRepeating()
                    sendToSpotify(.setRepeating(true))
                }
            } catch {
                guard generation == loadGeneration else { return }
                isStartingSpotify = false
                showSpotifyFailure(error)
            }
        }
    }

    private func keepSpotifyInBackground() {
        keeperRelease?.cancel()
        spotifyKeeper = BackgroundKeeper(bundleID: SpotifyApp.bundleID)
        onSpotifyTakingFocus?(spotifyKeeper != nil)
    }

    /// Once music plays, or didn't start. Spotify can still show itself shortly after.
    private func stopKeepingSpotifyInBackground(generation: Int) {
        // A newer start keeps its own.
        guard generation == loadGeneration || !isStartingSpotify else { return }
        keeperRelease?.cancel()
        keeperRelease = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.spotifyKeeper = nil
            self?.onSpotifyTakingFocus?(false)
        }
    }

    /// What Spotify plays once it has started, or nil if it doesn't within 30 seconds. The
    /// first start after opening it can take over 10.
    private func waitForSpotify(
        toPlay uri: String, after before: SpotifyApp.NowPlaying, generation: Int
    ) async throws -> SpotifyApp.NowPlaying? {
        for _ in 0..<120 where generation == loadGeneration {
            try await Task.sleep(for: .milliseconds(250))
            let now = try await spotify.nowPlaying()
            guard now.state == .playing else { continue }
            // When Spotify can't play something, it carries on with what was playing before.
            if now.trackURI == uri || before.state != .playing || now.trackURI != before.trackURI || now.position < 3 {
                return now
            }
        }
        return nil
    }

    /// Reads what Spotify is playing, if it's open and Stryv may control it. Never opens it or
    /// asks for permission.
    private func syncWithSpotify() {
        guard playsInSpotify else { return }
        let generation = loadGeneration
        Task {
            guard await spotify.isReachable(), let now = try? await spotify.nowPlaying(),
                  generation == loadGeneration else { return }
            receive(now)
        }
    }

    private func receive(_ now: SpotifyApp.NowPlaying) {
        guard playsInSpotify, !isStartingSpotify else { return }
        if now.state == .stopped {
            guard isLoadedInSpotify else { return }
            isLoadedInSpotify = false
            state = .ready
            duration = 0
            setPosition(0)
            return
        }
        let index = spotifyQueueIndex(of: now)
        // Something else you play in Spotify isn't this source's, until Stryv has started it.
        guard isLoadedInSpotify || index != nil || now.trackURI == selectedID else { return }
        isLoadedInSpotify = true
        let previousTrackID = trackID
        trackIndex = index
        trackID = index.map { queue[$0] } ?? now.trackURI
        trackTitle = now.title
        let isEpisode = now.trackURI?.hasPrefix("spotify:episode:") == true
        trackArtist = [now.artist, isEpisode ? now.album : nil].compactMap { $0 }.first { !$0.isEmpty }
        duration = now.duration
        state = now.state == .playing ? .playing : .paused
        setPosition(now.position)
        rememberTrack()
        if isEpisode, let show = trackArtist, let index = sources.firstIndex(where: { $0.id == selectedID && $0.name == Self.unnamedPodcast }) {
            sources[index].name = show
        }
        if trackID != previousTrackID || spotifyArtworkURL == nil { refreshSpotifyArtwork() }
        if isEpisode, trackID != previousTrackID || speed == nil || wantedSpeed != nil, speedProblem == nil { updateSpeed() }
    }

    /// Spotify can play another release of a listed song, with its own ID, where the listed one
    /// isn't available. Then the title and artist find it.
    private func spotifyQueueIndex(of now: SpotifyApp.NowPlaying) -> Int? {
        if let index = trackIndex, queue.indices.contains(index), queue[index] == now.trackURI { return index }
        if let uri = now.trackURI, let index = queue.firstIndex(of: uri) { return index }
        guard let title = now.title, let artist = now.artist else { return nil }
        return tracks.firstIndex { $0.title == title && $0.artist?.hasPrefix(artist) == true }
    }

    private func refreshSpotifyArtwork() {
        let expected = trackID
        Task {
            let url = await spotify.artworkURL()
            if playsInSpotify, trackID == expected { spotifyArtworkURL = url }
        }
    }

    private func sendToSpotify(_ command: SpotifyApp.Command) {
        let generation = loadGeneration
        Task {
            do {
                try await spotify.send(command)
            } catch {
                if generation == loadGeneration { showSpotifyFailure(error) }
            }
        }
    }

    /// Dragging the volume changes it faster than Spotify answers, so only the latest is sent.
    private func applySpotifyVolume() {
        guard isLoadedInSpotify, !isSendingVolume else { return }
        isSendingVolume = true
        Task {
            var sent: Int?
            while playsInSpotify, sent != Int(volume.rounded()) {
                let level = Int(volume.rounded())
                try? await spotify.send(.setVolume(level))
                sent = level
            }
            isSendingVolume = false
        }
    }

    /// Stops Spotify before another source is selected, and puts its repeat setting back.
    private func leaveSpotify() {
        guard playsInSpotify else { return }
        let pauses = isPlaying
        let repeating = spotifyRepeatingBefore
        spotifyRepeatingBefore = nil
        Task {
            if pauses { try? await spotify.send(.pause) }
            if let repeating { try? await spotify.send(.setRepeating(repeating)) }
        }
    }

    private func showSpotifyFailure(_ error: Error) {
        switch error as? SpotifyApp.Failure {
        case .notInstalled:
            state = .failed("Install the Spotify app to play this.")
        case .notAllowed:
            state = .failed("Allow Stryv to control Spotify in System Settings → Privacy & Security → Automation.")
        default:
            isLoadedInSpotify = false
            state = .failed("Spotify isn't responding.")
        }
        updatePositionTicker()
    }

    private func setPosition(_ seconds: TimeInterval) {
        position = seconds
        positionDate = Date()
        updatePositionTicker()
    }

    /// Moves the position on once a second while the popover shows it. YouTube's page reports
    /// its own.
    private func updatePositionTicker() {
        positionTicker?.invalidate()
        positionTicker = nil
        guard isDisplayed, playsInSpotify, state == .playing else { return }
        let start = (position: position, date: positionDate)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let rate = self.isEpisode ? self.speed ?? 1 : 1
                self.position = min(self.duration, start.position + Date().timeIntervalSince(start.date) * rate)
                // Spotify doesn't announce a repeating song starting over.
                if self.position >= self.duration { self.syncWithSpotify() }
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        positionTicker = timer
    }

    /// Reports player events to Stryv: readiness, state changes, track changes, and, while
    /// the popover is open, the position once a second during playback.
    private static let bridgeScript = """
    (() => {
      const post = (extra) => {
        const p = document.getElementById('movie_player');
        if (!p || !p.getPlayerState) return;
        const d = p.getVideoData ? p.getVideoData() : {};
        const list = (p.getPlaylist && p.getPlaylist()) || [];
        const v = p.querySelector('video');
        const size = v && v.videoWidth > 0 && v.videoHeight > 0 ? { portrait: v.videoHeight > v.videoWidth } : {};
        window.webkit.messageHandlers.stryvPlayer.postMessage(Object.assign({
          state: p.getPlayerState(),
          time: p.getCurrentTime ? p.getCurrentTime() : 0,
          duration: p.getDuration ? p.getDuration() : 0,
          title: d.title || '',
          videoId: d.video_id || '',
          index: p.getPlaylistIndex ? p.getPlaylistIndex() : 0,
          list: Array.from(list),
          unplayable: d.isPlayable === false
        }, size, extra || {}));
      };
      const attach = () => {
        const p = document.getElementById('movie_player');
        if (!p || !p.addEventListener || !p.getPlayerState) { setTimeout(attach, 250); return; }
        // YouTube goes back to automatic quality on every track. Repeating the setting at each
        // state change catches a new track before any of its video is fetched, and does
        // nothing when it's already set.
        let quality = 'auto';
        const applyQuality = () => { if (p.setPlaybackQualityRange) p.setPlaybackQualityRange(quality, quality); };
        window.stryvSetQuality = (value) => { quality = value; applyQuality(); };
        p.addEventListener('onStateChange', () => {
          if (quality !== 'auto') applyQuality();
          post();
        });
        p.addEventListener('onError', (code) => window.webkit.messageHandlers.stryvPlayer.postMessage({ error: Number(code) }));
        // The position only matters while the popover shows it.
        window.stryvPost = () => post();
        setInterval(() => { if (window.stryvReportsProgress && p.getPlayerState() === 1) post(); }, 1000);
        post({ ready: true });
      };
      attach();
    })();
    """
}

private extension FocusSource {
    var needsTrackDetails: Bool {
        tracks.isEmpty || tracks.contains { $0.title == nil }
    }
}

extension FocusPlayer: WKNavigationDelegate {
    /// The player page may only load YouTube's embed; anything else (such as "Watch on
    /// YouTube") is refused.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard navigationAction.targetFrame?.isMainFrame ?? true else {
            decisionHandler(.allow)
            return
        }
        let host = navigationAction.request.url?.host ?? ""
        let allowed = host.isEmpty || host == "www.youtube-nocookie.com" || navigationAction.request.url?.scheme == "about"
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationCommitted(navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationFinished(navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error: error)
    }
}

/// WKUserContentController retains its handlers; this breaks the cycle.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var player: FocusPlayer?

    init(_ player: FocusPlayer) {
        self.player = player
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { player?.receive(body) }
    }
}
