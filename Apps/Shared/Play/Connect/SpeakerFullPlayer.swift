import SwiftUI
import TracksCore

/// The full player for a song on one of your servers' speakers, its controls sent there, and
/// the speaker's own controls under the transport: volume, power, the speakers playing along,
/// and its page.
struct SpeakerFullPlayer: View {
    let address: SpeakerAddress
    var onNavigate: ((NowPlayingDestination) -> Void)?
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isMoving = false
    @State private var showsSettings = false
    @State private var showsUpNext = LaunchScene.opensQueue
    @State private var queue = ConnectedUpNext.Content.loading

    var body: some View {
        let speaker = model.speakers.speaker(address)
        let track = speaker.map { model.speakerTrack($0, on: address.serverID) }
        let onJump: ((ConnectedSong) -> Void)? = canControl(speaker) ? { jump($0) } : nil
        ConnectedFullPlayer(
            track: track,
            place: ConnectedPlace(name: speaker?.name ?? "", symbol: speaker?.symbol ?? "hifispeaker.fill"),
            isPlaying: speaker?.isPlaying == true,
            isSkipping: model.speakers.isSkipping(address),
            showsUpNext: $showsUpNext,
            columnExtra: 90,
            close: close,
            onNavigate: onNavigate
        ) { track in
            if let speaker { status(track, speaker: speaker) }
        } controls: { _ in
            if let speaker { controls(speaker) }
        } upNext: { track in
            ConnectedUpNext(track: track, content: queue, onJump: onJump) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { showsUpNext = false }
            }
        } menuItems: {
            Button(playHereTitle, systemImage: Self.playHereSymbol, action: playHere)
                .disabled(isMoving)
            if player.hasQueue {
                Button(showHereTitle, systemImage: "xmark.circle") {
                    model.control(nil)
                }
            }
            Button("Speaker Settings…", systemImage: "gearshape") { showsSettings = true }
        }
        .sheet(isPresented: $showsSettings) { settings }
        // Read when it's asked for, and again as the song or its order changes under it.
        .task(id: QueueKey(address: address, isShown: showsUpNext, item: speaker?.nowPlaying?.itemID, shuffle: speaker?.playback?.shuffle)) {
            guard showsUpNext else { return }
            // A skip to a song in the list shows what's left at once; anything else, as a
            // reshuffle, shows nothing rather than an order that's gone.
            if case .songs(let songs) = queue, let left = ConnectedQueue.remaining(songs, after: speaker?.nowPlaying?.itemID, id: \.id) {
                queue = .songs(left)
            } else {
                queue = .loading
            }
            await loadQueue()
        }
    }

    private struct QueueKey: Equatable {
        let address: SpeakerAddress
        let isShown: Bool
        let item: String?
        let shuffle: Bool?
    }

    private func canControl(_ speaker: TracksideSpeaker?) -> Bool {
        guard let speaker else { return false }
        return model.speakers.canControl(address.serverID) && speaker.isReachable
    }

    /// What's wrong right now, said once and calmly.
    private func notice(_ speaker: TracksideSpeaker) -> String? {
        if let problem = model.speakers.problem(for: address) { return problem.message }
        if model.speakers.board(address.serverID)?.isServerReachable == false { return String(localized: "Can't Reach Your Server") }
        if speaker.availability == .poweredOff || speaker.powered == false { return String(localized: "\(speaker.name) is turned off.") }
        if !speaker.isReachable { return String(localized: "Can't Reach \(speaker.name)") }
        return nil
    }

    private func transport(_ speaker: TracksideSpeaker) -> ConnectedTransportModel {
        let isPlaying = speaker.isPlaying
        let repeatMode = speaker.playback?.repeatMode ?? .off
        let shuffle = speaker.playback?.shuffle == true
        return ConnectedTransportModel(
            isPlaying: isPlaying,
            canPause: speaker.can(.pause),
            canSkip: speaker.can(.nextPrevious),
            isBusy: model.speakers.isConnecting(address) || speaker.playback?.state == .buffering,
            shuffle: speaker.can(.shuffle) ? shuffle : nil,
            repeatMode: speaker.can(.repeatMode) ? repeatMode : nil,
            placeName: speaker.name,
            playPause: { model.speakers.perform(isPlaying ? .pause : .play, on: address) },
            previous: { model.speakers.perform(.previous, on: address) },
            next: { model.speakers.perform(.next, on: address) },
            toggleShuffle: { model.speakers.change(TracksideSpeakerChange(shuffle: !shuffle), on: address) },
            cycleRepeat: {
                let next: TracksideSpeaker.Repeat = switch repeatMode {
                case .off, .unknown: .all
                case .all: .one
                case .one: .off
                }
                model.speakers.change(TracksideSpeakerChange(repeatMode: next), on: address)
            }
        )
    }

    @ViewBuilder
    private func scrubber(_ speaker: TracksideSpeaker) -> some View {
        if let duration = speaker.nowPlaying?.duration {
            if speaker.can(.seek), canControl(speaker) {
                Scrubber(duration: duration, isPlaying: speaker.isPlaying, time: { model.speakers.position(of: address, at: .now) ?? 0 }, interval: Scrubber.platformInterval) { time in
                    model.speakers.perform(.seek(time), on: address)
                }
            } else {
                SpeakerScrubber(address: address, speaker: speaker)
            }
        } else {
            LiveScrubber()
        }
    }

    private func loadQueue() async {
        guard let speaker = model.speakers.speaker(address), speaker.can(.queue) else {
            queue = .songs([])
            return
        }
        do {
            let found = try await model.speakers.queue(of: address, limit: 100)
            guard !Task.isCancelled else { return }
            let client = model.yourMusic.servers.tracksideClient(for: address.serverID)
            queue = .songs(found.upNext.map { item in
                ConnectedSong(
                    id: item.itemID,
                    title: item.title,
                    artist: item.artist ?? "",
                    cover: .url(artworkURL(item.artworkID, client: client), seed: item.album ?? item.title),
                    duration: item.durationMS.map { TimeInterval($0) / 1_000 },
                    jumpID: item.itemID
                )
            })
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            queue = .failed
        }
    }

    private func artworkURL(_ id: String?, client: TracksideClient?) -> String? {
        guard let id else { return nil }
        #if DEBUG
        if address.serverID == SpeakerPlayerDemo.serverID { return SpeakerPlayerDemo.artworkURL(id) }
        #endif
        return client?.artworkURL(id: id).absoluteString
    }

    private func jump(_ song: ConnectedSong) {
        guard let itemID = song.jumpID else { return }
        model.speakers.perform(.jump(itemID: itemID), on: address)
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

    private func playHere() {
        isMoving = true
        Task {
            let moved = await model.playHere(from: address)
            isMoving = false
            if !moved { player.confirm(String(localized: "Couldn't Find This Song Here")) }
        }
    }
}

#if os(macOS)
extension SpeakerFullPlayer {
    private func status(_ track: PlayerTrack, speaker: TracksideSpeaker) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RemotePlayCount(track: track)
                .padding(.top, 6)
            ConnectedNotice(text: notice(speaker))
                .padding(.top, 2)
        }
    }

    private func controls(_ speaker: TracksideSpeaker) -> some View {
        VStack(spacing: 0) {
            scrubber(speaker)

            ConnectedTransport(model: transport(speaker))
                .disabled(!canControl(speaker))
                .padding(.top, 16)

            SpeakerDeviceControls(address: address, speaker: speaker) { showsSettings = true }
                .padding(.top, 20)

            HStack(spacing: 6) {
                Spacer(minLength: 8)
                if speaker.can(.queue) {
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
                .disabled(isMoving)
                .help("Play on This Mac, from where it's got to")
            }
            .padding(.top, 16)
        }
    }

    private var settings: some View {
        SpeakerSettingsPage(address: address)
    }
}
#else
extension SpeakerFullPlayer {
    private func status(_ track: PlayerTrack, speaker: TracksideSpeaker) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RemotePlayCount(track: track)
            ConnectedNotice(text: notice(speaker))
        }
        .padding(.top, 4)
    }

    private func controls(_ speaker: TracksideSpeaker) -> some View {
        VStack(spacing: 22) {
            scrubber(speaker)
            ConnectedTransport(model: transport(speaker))
                .disabled(!canControl(speaker))
            SpeakerDeviceControls(address: address, speaker: speaker) { showsSettings = true }
            if speaker.can(.queue) {
                HStack {
                    Spacer()
                    ConnectedUpNextToggle(isOn: $showsUpNext)
                }
            }
        }
    }

    private var settings: some View {
        NavigationStack {
            SpeakerSettingsPage(address: address)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark", role: .close) { showsSettings = false }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
