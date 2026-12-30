import StryvCore
import SwiftUI

/// Focus music as a now-playing strip. Expanding it reveals seeking, volume and the audio/video
/// switch.
struct FocusMusicView: View {
    @EnvironmentObject private var player: FocusPlayer
    @AppStorage("focusMusicExpanded") private var isExpanded = false
    @State private var showsTracks = false
    @State private var isAdding = false
    @State private var newLink = ""
    @State private var newName = ""
    @State private var videoOnly = false
    @State private var addFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isAdding {
                addForm
            } else if player.selectedSource == nil {
                emptyState
            } else {
                strip
                if case .failed(let message) = player.state {
                    failure(message)
                }
                if showsTracks, player.queue.count > 1 {
                    TrackList(tracks: player.tracks, currentIndex: player.trackIndex, isPlaying: player.isPlaying) {
                        player.playTrack(at: $0)
                    }
                    .id(player.selectedID)
                    .transition(.opacity)
                }
                if isExpanded {
                    details
                        .transition(.opacity)
                }
            }
        }
    }

    // MARK: Strip

    private var strip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                Artwork(url: player.artworkURL)
                VStack(alignment: .leading, spacing: 2) {
                    trackLabel
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help([player.trackTitle, player.trackArtist].compactMap { $0 }.joined(separator: " · "))
                    HStack(spacing: 6) {
                        sourceMenu
                        if player.queue.count > 1 {
                            tracksToggle
                        }
                    }
                }
                .layoutPriority(1)
                if player.state == .loading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 32, height: 32)
                } else {
                    IconButton(systemImage: player.isPlaying ? "pause.fill" : "play.fill", size: 32, filled: true) {
                        player.togglePlayback()
                    }
                    .help(player.isPlaying ? "Pause" : "Play")
                }
                if !isSingle {
                    IconButton(systemImage: "forward.fill", size: 26) { player.nextTrack() }
                        .help("Next track")
                }
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .frame(width: 20, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Fewer controls" : player.canChangeSpeed ? "Volume, seeking and speed" : player.playsInSpotify ? "Volume and seeking" : "Volume, seeking and video")
            }
            if !isExpanded {
                ThinProgress(fraction: player.duration > 0 ? player.position / player.duration : 0)
            }
        }
    }

    private var trackLabel: Text {
        let title = Text(player.trackTitle ?? (player.state == .loading ? "Loading…" : "Focus music"))
            .font(TypeScale.bodyStrong)
        guard player.trackTitle != nil, let artist = player.trackArtist else { return title }
        return title + Text("  \(artist)").font(TypeScale.body).foregroundColor(.secondary)
    }

    private var tracksToggle: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { showsTracks.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 9, weight: .semibold))
                Text(player.trackIndex.map { "\($0 + 1)/\(player.queue.count)" } ?? "Tracks")
                    .font(TypeScale.meta.monospacedDigit())
            }
            .foregroundStyle(showsTracks ? Theme.ember : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(showsTracks ? "Hide tracks" : "Choose a track")
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            if player.showsVideo, !player.playsInSpotify {
                VideoSurface(player: player)
                    .aspectRatio(player.showsPortrait ? 9 / 16 : 16 / 9, contentMode: .fit)
                    .frame(width: player.showsPortrait ? 180 : nil, height: player.showsPortrait ? 320 : nil)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(maxWidth: .infinity)
            }
            ProgressScrubber(position: player.position, duration: player.duration) { player.seek(to: $0) }
            HStack(spacing: 10) {
                IconButton(systemImage: isSingle ? "backward.end.fill" : "backward.fill", size: 26) { player.previousTrack() }
                    .help(isSingle ? "Start over" : "Previous track")
                Image(systemName: volumeIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VolumeSlider(volume: $player.volume)
                    .frame(minWidth: 150, maxWidth: .infinity)
                    .help("Volume \(Int(player.volume))%")
                if player.canChangeSpeed {
                    speedMenu
                }
                if !player.playsInSpotify {
                    Picker("Mode", selection: $player.showsVideo) {
                        Image(systemName: "waveform").help("Audio only").tag(false)
                        Image(systemName: "play.rectangle").help("Show video").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }

    private var speedMenu: some View {
        Menu {
            switch player.speedProblem {
            case .needsAccessibility:
                Text("Stryv needs Accessibility access to change the speed")
                Button("Open System Settings…") { AX.requestTrust() }
            case .needsRestart:
                Text("Spotify was opened without speed control")
                Button("Restart Spotify") { player.restartSpotifyForSpeed() }
            case .unavailable, nil:
                if player.speedProblem == .unavailable { Text("Spotify didn’t offer a speed. Try again:") }
                ForEach(speedChoices, id: \.self) { speed in
                    Button { player.setSpeed(speed) } label: {
                        if speed == player.speed {
                            Label(SpotifySpeed.label(speed), systemImage: "checkmark")
                        } else {
                            Text(SpotifySpeed.label(speed))
                        }
                    }
                }
            }
        } label: {
            Text(player.speed.map(SpotifySpeed.label) ?? "Speed")
                .font(TypeScale.meta.weight(.semibold).monospacedDigit())
                .foregroundStyle(player.speed.map { $0 != 1 } == true ? Theme.ember : Color.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback speed")
        .accessibilityLabel("Playback speed")
    }

    /// With the current one, which Spotify can have set to one that isn't listed.
    private var speedChoices: [Double] {
        Set(SpotifySpeed.choices + [player.speed].compactMap { $0 }).sorted()
    }

    private var isSingle: Bool {
        player.selectedSource?.isSingle == true
    }

    private var volumeIcon: String {
        switch player.volume {
        case 0: "speaker.slash.fill"
        case ..<34: "speaker.wave.1.fill"
        case ..<67: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }

    private func failure(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(message)
                .font(TypeScale.meta)
                .foregroundStyle(Theme.ember)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Try again") { player.reload() }
                .buttonStyle(TextActionStyle())
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Play something from YouTube or Spotify while you work. YouTube music keeps playing while YouTube is blocked.")
                .font(TypeScale.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add music") { isAdding = true }
                .buttonStyle(TextActionStyle())
        }
    }

    // MARK: Sources

    private var sourceMenu: some View {
        Menu {
            let groups = [
                ("Playlists", player.sources.filter { !$0.isSpotify && !$0.isSingle }),
                ("Videos", player.sources.filter { !$0.isSpotify && $0.isSingle }),
                ("Spotify", player.sources.filter(\.isSpotify)),
            ].filter { !$0.1.isEmpty }
            if groups.count < 2 {
                sourceItems(player.sources)
            } else {
                ForEach(groups, id: \.0) { title, sources in
                    Section(title) { sourceItems(sources) }
                }
            }
            Divider()
            Button("Add music…") { isAdding = true }
            Button("Reload player") { player.reload() }
            if let selected = player.selectedSource {
                Button("Remove “\(Format.truncated(selected.displayName, to: 40))”", role: .destructive) { player.removeSelected() }
            }
        } label: {
            HStack(spacing: 3) {
                Text(sourceLabel)
                    .font(TypeScale.meta)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Switch music")
    }

    private func sourceItems(_ sources: [FocusSource]) -> some View {
        ForEach(sources) { source in
            let name = Format.truncated(source.displayName, to: 50)
            Button {
                player.select(source.id)
            } label: {
                if source.id == player.selectedID {
                    Label(name, systemImage: "checkmark")
                } else {
                    Text(name)
                }
            }
        }
    }

    /// A video or song usually goes by its own title, which is already shown above this label.
    private var sourceLabel: String {
        guard let source = player.selectedSource else { return "Playlists" }
        if source.isSingle, source.name == player.trackTitle { return source.kindName }
        return Format.truncated(source.displayName, to: 28)
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add music")
                .font(TypeScale.title)
            InputWell(systemImage: "link", placeholder: "YouTube or Spotify link", text: $newLink, onSubmit: add)
                .onChange(of: newLink) { addFailed = false }
            if let link = YouTubeLink(newLink), link.videoID != nil, link.playlistID != nil {
                Picker("Add", selection: $videoOnly) {
                    Text("Whole playlist").tag(false)
                    Text("Just this video").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } else if SpotifyLink(newLink)?.songURI != nil {
                Picker("Add", selection: $videoOnly) {
                    Text("Whole album").tag(false)
                    Text("Just this song").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            InputWell(systemImage: "textformat", placeholder: "Name (uses its own title if empty)", text: $newName, onSubmit: add)
            Text(addHint)
                .font(TypeScale.meta)
                .foregroundStyle(addFailed ? Theme.ember : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Cancel") { resetForm() }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .buttonStyle(EmberButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(newLink.isEmpty)
            }
        }
    }

    private var addHint: String {
        if addFailed { return "That isn't a YouTube playlist, video or Short, or a Spotify playlist, album, song or podcast." }
        if SpotifyLink(newLink) != nil { return "It plays in the Spotify app, which opens in the background. Private playlists play without a track list." }
        return "YouTube playlists and videos must be Public or Unlisted. Spotify plays through its own app."
    }

    private func add() {
        // Return can reach this through both the field and the default button.
        guard isAdding, !newLink.isEmpty else { return }
        if let link = SpotifyLink(newLink) {
            player.add(videoOnly ? link.songLink ?? link : link, name: newName)
        } else if let link = YouTubeLink(newLink) {
            player.add(link, name: newName, videoOnly: videoOnly)
        } else {
            addFailed = true
            return
        }
        resetForm()
    }

    private func resetForm() {
        isAdding = false
        newLink = ""
        newName = ""
        videoOnly = false
        addFailed = false
    }
}

/// The playlist's tracks. Opens scrolled to the current one; clicking a track plays it.
private struct TrackList: View {
    let tracks: [FocusTrack]
    let currentIndex: Int?
    let isPlaying: Bool
    let onPlay: (Int) -> Void

    private static let rowHeight: CGFloat = 30
    private static let visibleRows: CGFloat = 6.5

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                        TrackRow(
                            number: index + 1,
                            track: track,
                            isCurrent: index == currentIndex,
                            isPlaying: isPlaying
                        ) { onPlay(index) }
                        .frame(height: Self.rowHeight)
                    }
                }
            }
            .frame(height: Self.rowHeight * min(CGFloat(tracks.count), Self.visibleRows))
            .onAppear { if let currentIndex { proxy.scrollTo(currentIndex, anchor: .center) } }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.wash))
    }
}

private struct TrackRow: View {
    let number: Int
    let track: FocusTrack
    let isCurrent: Bool
    let isPlaying: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                marker
                    .frame(width: 20)
                label
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let length = track.length {
                    Text(length)
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isHovered ? Theme.washStrong : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help([track.title, track.artist].compactMap { $0 }.joined(separator: " · "))
    }

    private var label: Text {
        let title = Text(track.title ?? "Track \(number)")
            .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
            .foregroundColor(isCurrent ? Theme.ember : .primary)
        guard let artist = track.artist else { return title }
        return title + Text("  \(artist)").font(.system(size: 12)).foregroundColor(.secondary)
    }

    @ViewBuilder
    private var marker: some View {
        if isCurrent {
            Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.ember)
        } else if isHovered {
            Image(systemName: "play.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        } else {
            Text("\(number)")
                .font(TypeScale.meta.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// Shows the player's video in the popover by borrowing the app-owned web view; it goes
/// back to the invisible window when video mode is switched off or the details collapse.
private struct VideoSurface: NSViewRepresentable {
    let player: FocusPlayer

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        player.showVideo(in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        player.showVideo(in: container)
    }

    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) {
        coordinator.player.hideVideo(from: container)
    }

    func makeCoordinator() -> Coordinator { Coordinator(player: player) }

    final class Coordinator {
        let player: FocusPlayer
        init(player: FocusPlayer) { self.player = player }
    }
}

private struct Artwork: View {
    let url: URL?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.washStrong)
            Image(systemName: "music.note")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ember)
            if let url {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color.clear
                }
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Hairline playback progress under the collapsed strip.
private struct ThinProgress: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.wash)
                Capsule().fill(Theme.amber).frame(width: geometry.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 2)
    }
}

/// The volume, to click or drag. Drawn in SwiftUI: the system slider makes the popover set up
/// GPU drawing, which briefly takes over 100 MB each time it opens.
private struct VolumeSlider: View {
    /// 0...100
    @Binding var volume: Double
    private static let thumb: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - Self.thumb)
            let x = travel * min(1, max(0, volume / 100))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.washStrong).frame(height: 4)
                Capsule().fill(Theme.ember).frame(width: x + Self.thumb / 2, height: 4)
                Circle().fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                    .frame(width: Self.thumb, height: Self.thumb)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    volume = min(1, max(0, (value.location.x - Self.thumb / 2) / travel)) * 100
                }
            )
        }
        .frame(height: 16)
        // Reads and adjusts as the system slider to VoiceOver.
        .accessibilityRepresentation {
            Slider(value: $volume, in: 0...100) { Text("Volume") }
        }
    }
}

/// Progress bar you can click or drag to seek.
private struct ProgressScrubber: View {
    let position: TimeInterval
    let duration: TimeInterval
    let onSeek: (Double) -> Void
    @State private var dragFraction: Double?

    private var fraction: Double {
        dragFraction ?? (duration > 0 ? min(1, position / duration) : 0)
    }

    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.wash).frame(height: 4)
                    Capsule().fill(Theme.amber).frame(width: max(4, geometry.size.width * fraction), height: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { dragFraction = min(1, max(0, $0.location.x / geometry.size.width)) }
                        .onEnded { value in
                            onSeek(min(1, max(0, value.location.x / geometry.size.width)))
                            dragFraction = nil
                        }
                )
            }
            .frame(height: 12)
            .disabled(duration <= 0)
            HStack {
                Text(Format.clock(duration > 0 ? fraction * duration : 0))
                Spacer()
                Text(Format.clock(duration))
            }
            .font(TypeScale.meta.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}
