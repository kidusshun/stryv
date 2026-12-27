import AppKit

/// Controls the Spotify app with Apple events, the way AppleScript does. That plays full songs
/// with the account already signed in there, and needs no Spotify developer key. macOS asks once
/// whether Stryv may control Spotify.
@MainActor
final class SpotifyApp {
    enum Failure: Error, Equatable {
        case notInstalled
        case notAllowed
        case notResponding
    }

    enum PlayState: Sendable {
        case stopped, playing, paused
    }

    /// What Spotify is playing, from any source.
    struct NowPlaying: Sendable {
        var state: PlayState
        var trackURI: String?
        var title: String?
        /// Often empty for a podcast episode.
        var artist: String?
        /// The podcast's name for an episode.
        var album: String?
        var duration: TimeInterval
        var position: TimeInterval
    }

    enum Command: Sendable {
        case play
        case pause
        case next
        case previous
        case seek(TimeInterval)
        case setVolume(Int)
        case setRepeating(Bool)
    }

    /// Called when Spotify starts, pauses, stops or changes track, whoever caused it.
    var onChange: ((NowPlaying) -> Void)?

    nonisolated static let bundleID = "com.spotify.client"
    /// Apple events wait for Spotify's answer, so they're sent off the main thread, in order.
    private let queue = DispatchQueue(label: "com.stryv.mac.spotify", qos: .userInitiated)
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init() {
        // Spotify announces every change itself, so nothing needs polling.
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main
        ) { [weak self] notification in
            let now = Self.nowPlaying(from: notification.userInfo ?? [:])
            MainActor.assumeIsolated { self?.onChange?(now) }
        }))
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleID else { return }
            MainActor.assumeIsolated { self?.onChange?(NowPlaying(state: .stopped, duration: 0, position: 0)) }
        }))
    }

    deinit {
        for observer in observers { observer.center.removeObserver(observer.token) }
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    /// Opens Spotify in the background if needed, asks for permission to control it, and waits
    /// until it answers.
    func prepare() async throws {
        var launched = false
        if !isRunning {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else {
                throw Failure.notInstalled
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.hides = true
            // Without this, Spotify brings its window to the front once it has started.
            configuration.arguments = ["--minimized"]
            configuration.addsToRecentItems = false
            do {
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                launched = true
            } catch {
                throw Failure.notResponding
            }
        }
        // Waits for the answer when macOS asks. Sending an event right away would time out
        // behind the question instead.
        try await perform { try Self.checkPermission(asking: true) }
        guard launched else { return }
        for _ in 0..<30 {
            if (try? await nowPlaying()) != nil { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Failure.notResponding
    }

    /// Whether Stryv can talk to Spotify now, without opening it or asking the user.
    func isReachable() async -> Bool {
        guard isRunning else { return false }
        return (try? await perform { try Self.checkPermission(asking: false) }) != nil
    }

    func send(_ command: Command) async throws {
        try await perform { try Self.execute(command) }
    }

    /// Starts a track within a playlist or album, or the context itself without a track.
    func start(track: String?, context: String) async throws {
        try await perform { try Self.start(track: track, context: context) }
    }

    /// What Spotify is playing right now.
    func nowPlaying() async throws -> NowPlaying {
        try await perform {
            let state: PlayState = switch try Self.get("pPlS").enumCodeValue {
            case Self.code("kPSP"): .playing
            case Self.code("kPSp"): .paused
            default: .stopped
            }
            guard state != .stopped else { return NowPlaying(state: .stopped, duration: 0, position: 0) }
            return NowPlaying(
                state: state,
                trackURI: try Self.get("ID  ", ofTrack: true).stringValue,
                title: try Self.get("pnam", ofTrack: true).stringValue,
                artist: try Self.get("pArt", ofTrack: true).stringValue,
                album: try Self.get("pAlb", ofTrack: true).stringValue,
                duration: Double(try Self.get("pDur", ofTrack: true).int32Value) / 1000,
                position: try Self.get("pPos").doubleValue
            )
        }
    }

    func artworkURL() async -> URL? {
        let address = try? await perform { try Self.get("aUrl", ofTrack: true).stringValue }
        return address.flatMap { $0 }.flatMap(URL.init(string:))
    }

    func isRepeating() async -> Bool? {
        try? await perform { try Self.get("pRep").booleanValue }
    }

    private func perform<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    // MARK: - Apple events

    private nonisolated static func checkPermission(asking: Bool) throws {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let address = target.aeDesc else { throw Failure.notResponding }
        switch AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, asking) {
        case noErr: return
        case OSStatus(errAEEventNotPermitted), OSStatus(errAEEventWouldRequireUserConsent): throw Failure.notAllowed
        default: throw Failure.notResponding
        }
    }

    /// The codes come from Spotify's scripting dictionary (`sdef /Applications/Spotify.app`).
    private nonisolated static func execute(_ command: Command) throws {
        switch command {
        case .play: try send("spfy", "Play")
        case .pause: try send("spfy", "Paus")
        case .next: try send("spfy", "Next")
        case .previous: try send("spfy", "Prev")
        case .seek(let seconds): try set("pPos", NSAppleEventDescriptor(double: seconds))
        case .setVolume(let volume): try set("pVol", NSAppleEventDescriptor(int32: Int32(volume)))
        case .setRepeating(let repeats): try set("pRep", NSAppleEventDescriptor(boolean: repeats))
        }
    }

    private nonisolated static func start(track: String?, context: String) throws {
        var parameters = [keyDirectObject: NSAppleEventDescriptor(string: track ?? context)]
        if track != nil { parameters[code("cotx")] = NSAppleEventDescriptor(string: context) }
        try send("spfy", "PCtx", parameters)
    }

    private nonisolated static func get(_ property: String, ofTrack: Bool = false) throws -> NSAppleEventDescriptor {
        let container = ofTrack ? specifier("pTrk", in: .null()) : .null()
        let reply = try send("core", "getd", [keyDirectObject: specifier(property, in: container)])
        guard let value = reply.paramDescriptor(forKeyword: keyDirectObject) else { throw Failure.notResponding }
        return value
    }

    private nonisolated static func set(_ property: String, _ value: NSAppleEventDescriptor) throws {
        try send("core", "setd", [keyDirectObject: specifier(property, in: .null()), code("data"): value])
    }

    /// "The property … of …", as an Apple event object.
    private nonisolated static func specifier(_ property: String, in container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: code("form"))
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(property)), forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    @discardableResult
    private nonisolated static func send(
        _ eventClass: String, _ eventID: String, _ parameters: [AEKeyword: NSAppleEventDescriptor] = [:]
    ) throws -> NSAppleEventDescriptor {
        // An event to an app that isn't running would launch it, in front.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { throw Failure.notResponding }
        let event = NSAppleEventDescriptor(
            eventClass: code(eventClass),
            eventID: code(eventID),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        for (key, value) in parameters { event.setParam(value, forKeyword: key) }
        do {
            return try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 5)
        } catch {
            throw (error as NSError).code == errAEEventNotPermitted ? Failure.notAllowed : Failure.notResponding
        }
    }

    private nonisolated static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { $0 << 8 + FourCharCode($1) }
    }

    private nonisolated static func nowPlaying(from info: [AnyHashable: Any]) -> NowPlaying {
        let state: PlayState = switch info["Player State"] as? String {
        case "Playing": .playing
        case "Paused": .paused
        default: .stopped
        }
        return NowPlaying(
            state: state,
            trackURI: info["Track ID"] as? String,
            title: info["Name"] as? String,
            artist: info["Artist"] as? String,
            album: info["Album"] as? String,
            duration: ((info["Duration"] as? NSNumber)?.doubleValue ?? 0) / 1000,
            position: (info["Playback Position"] as? NSNumber)?.doubleValue ?? 0
        )
    }
}
