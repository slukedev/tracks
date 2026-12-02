import SwiftUI
import TracksCore

/// The full player for a song on another of your devices, its controls sent there. Play on
/// This Mac (or iPhone) brings it here from where it's got to.
struct RemoteFullPlayer: View {
    let device: NearbyDevices.Device
    /// The device went away with the player open: its last song stays on show, still, and
    /// says so, until it's back.
    var isGone = false
    var onNavigate: ((NowPlayingDestination) -> Void)?
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    /// The song as found in the music this device plays from, once it's been looked for.
    @State private var resolved: PlayerTrack?
    @State private var isMoving = false
    @State private var showsUpNext = LaunchScene.opensQueue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = shownState
        let named = AppModel.remoteTrack(state, on: device)
        let track = resolved.flatMap { $0.songIdentity == named.songIdentity ? $0 : nil } ?? named
        ConnectedFullPlayer(
            track: track,
            place: ConnectedPlace(name: device.nameWithSpeakers, symbol: device.kind.symbol),
            isPlaying: state.isPlaying,
            isSkipping: !isGone && model.nearby.isSkipping(device),
            showsUpNext: $showsUpNext,
            close: close,
            onNavigate: onNavigate
        ) { track in
            status(track)
        } controls: { track in
            controls(track, state: state)
        } upNext: { track in
            ConnectedUpNext(track: track, content: .songs(upNext(state))) { setUpNext(false) }
        } menuItems: {
            Button(playHereTitle, systemImage: Self.playHereSymbol, action: playHere)
                .disabled(isMoving || isGone)
            Button(showHereTitle, systemImage: "xmark.circle") {
                model.control(nil)
            }
        }
        .task(id: named.songIdentity) {
            resolved = await model.resolve(named)
        }
        // A new song starts on its cover.
        .onChange(of: named.songIdentity) { setUpNext(false) }
    }

    private var shownState: NearbyState {
        if isGone { return device.state ?? NearbyState() }
        return model.nearby.shownState(of: device) ?? NearbyState()
    }

    /// What's wrong right now, said once and calmly.
    private var notice: String? {
        if isGone { return String(localized: "Lost Connection to \(device.name)") }
        if model.nearby.isUnreachable(device) { return String(localized: "Can't Reach \(device.name)") }
        return nil
    }

    private func setUpNext(_ isOn: Bool) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { showsUpNext = isOn }
    }

    private func upNext(_ state: NearbyState) -> [ConnectedSong] {
        (state.upNext ?? []).enumerated().map { index, song in
            ConnectedSong(
                id: "\(index).\(SongIdentity.key(title: song.title, artistName: song.artist))",
                title: song.title,
                artist: song.artist,
                cover: .url(nil, seed: song.album ?? song.title),
                duration: song.duration,
                jumpID: nil
            )
        }
    }

    private func transport(_ state: NearbyState) -> ConnectedTransportModel {
        ConnectedTransportModel(
            isPlaying: state.isPlaying,
            canSkipBack: state.canSkipBack,
            canSkipForward: state.canSkipForward,
            placeName: device.name,
            playPause: { model.nearby.perform(state.isPlaying ? .pause : .play, on: device) },
            previous: { model.nearby.perform(.previous, on: device) },
            next: { model.nearby.perform(.next, on: device) }
        )
    }

    @ViewBuilder
    private func scrubber(_ state: NearbyState) -> some View {
        if let duration = state.duration, duration > 0 {
            Scrubber(duration: duration, isPlaying: state.isPlaying, time: { shownState.position(at: .now) ?? 0 }, interval: Scrubber.platformInterval) { time in
                model.nearby.perform(.seek(time), on: device)
            }
            .disabled(isGone)
        } else {
            LiveScrubber()
        }
    }

    private var playHereTitle: LocalizedStringKey {
        switch NearbyDevices.thisKind {
        case .iPhone: "Play on This iPhone"
        case .iPad: "Play on This iPad"
        default: "Play on This Mac"
        }
    }

    private static var playHereSymbol: String {
        #if os(macOS)
        "laptopcomputer"
        #else
        NearbyDevices.thisDeviceSymbol
        #endif
    }

    private var showHereTitle: LocalizedStringKey {
        switch NearbyDevices.thisKind {
        case .iPhone: "Show This iPhone's Player"
        case .iPad: "Show This iPad's Player"
        default: "Show This Mac's Player"
        }
    }

    /// Brings the song here. The full player stays open on the device's song until it arrives,
    /// then goes on with it, now this device's; one that isn't found leaves the device in control.
    private func playHere() {
        isMoving = true
        Task {
            let moved = await model.playHere(from: device)
            isMoving = false
            if !moved { player.confirm(String(localized: "Couldn't Find This Song Here")) }
        }
    }
}

#if os(macOS)
extension RemoteFullPlayer {
    private func status(_ track: PlayerTrack) -> some View {
        RemotePlayCount(track: track)
            .font(.title3)
            .padding(.top, 6)
    }

    private func controls(_ track: PlayerTrack, state: NearbyState) -> some View {
        VStack(spacing: 0) {
            scrubber(state)

            ConnectedTransport(model: transport(state))
                .disabled(isGone)
                .padding(.top, 16)

            HStack(spacing: 6) {
                if track.song != nil || track.local != nil {
                    FavoriteStarButton(track: track) { systemImage, _ in
                        Label("Favorite", systemImage: systemImage)
                    }
                    .menuStyle(.button)
                    .buttonStyle(BarIconButtonStyle(diameter: 36))
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                if let notice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .transition(.opacity)
                }
                Spacer(minLength: 8)
                if state.upNext != nil {
                    ConnectedUpNextToggle(isOn: $showsUpNext)
                }
                Button(action: playHere) {
                    if isMoving {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Play on This Mac", systemImage: "laptopcomputer")
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(isMoving || isGone)
                .help("Play on This Mac, from where it's got to")
            }
            .labelStyle(.iconOnly)
            .animation(.easeOut(duration: 0.2), value: notice)
            .padding(.top, 24)
        }
    }
}
#else
extension RemoteFullPlayer {
    private func status(_ track: PlayerTrack) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RemotePlayCount(track: track)
            ConnectedNotice(text: notice)
        }
        .padding(.top, 4)
    }

    private func controls(_ track: PlayerTrack, state: NearbyState) -> some View {
        VStack(spacing: 22) {
            scrubber(state)
            ConnectedTransport(model: transport(state))
                .disabled(isGone)
            HStack {
                if track.song != nil || track.local != nil {
                    FavoriteStarButton(track: track) { systemImage, isOn in
                        Image(systemName: systemImage)
                            .font(.title3)
                            .foregroundStyle(.primary.opacity(isOn ? 1 : 0.7))
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                // Devices from before Up Next was sent have none to show.
                if state.upNext != nil {
                    ConnectedUpNextToggle(isOn: $showsUpNext)
                }
            }
            .frame(minHeight: 44)
        }
    }
}
#endif

/// A calm line under the song when something's wrong where the music is.
struct ConnectedNotice: View {
    let text: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let text {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    #if os(iOS)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.7))
                    #else
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    #endif
                    .lineLimit(2)
                    .transition(.opacity)
            }
        }
        .animation(Design.Motion.reduced(Design.Motion.fade, reduceMotion: reduceMotion), value: text)
    }
}

/// How often you've heard the song, from your history: the same words as this device's own
/// player, without the ring that counts a play here.
struct RemotePlayCount: View {
    let track: PlayerTrack
    @Environment(PlayFeed.self) private var feed

    var body: some View {
        let plays = feed.facts(for: track)?.plays ?? 0
        Group {
            if plays == 0 {
                Text("First listen")
            } else {
                Text("^[\(plays) play](inflect: true)")
            }
        }
        .font(.subheadline.weight(.medium))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
