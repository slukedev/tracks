#if DEBUG
import Foundation
import Synchronization
import TracksCore

/// `-TracksSpeakerPlayer YES` (or `paused`, `offline`) with demo data: a home server's
/// speaker playing an album, controlled from the main player, for screenshots and measuring the
/// speaker's full player without a server. It answers as a server does, a moment later.
nonisolated enum SpeakerPlayerDemo {
    static let serverID = "sample-server"
    static let speakerID = "sample-kitchen"

    @MainActor
    static func start(in model: AppModel) {
        guard DemoMode.isRequestedAtLaunch, let mode = UserDefaults.standard.string(forKey: "TracksSpeakerPlayer") else { return }
        let service = Service(mode: mode)
        model.speakers.attach(serverID: serverID, name: "Home Server", service: service, canControl: true)
        model.control(speaker: SpeakerAddress(serverID: serverID, speakerID: speakerID))
    }

    /// The demo's covers, which `-TracksDemoCovers` lists, for the sample's songs.
    static func artworkURL(_ id: String) -> String? {
        let covers = UserDefaults.standard.string(forKey: "TracksDemoCovers")?.split(separator: "|").map(String.init) ?? []
        guard let index = Int(id.dropFirst("cover".count)), !covers.isEmpty else { return nil }
        return covers[index % covers.count]
    }

    private static let songs: [(title: String, artist: String, seconds: Int)] = [
        ("Low Tide Radio", "The Marlowes", 236),
        ("Harbour Lights", "The Marlowes", 201),
        ("Salt and Static", "The Marlowes", 254),
        ("Night Ferry", "The Marlowes", 188),
        ("Glass Coast", "The Marlowes", 222),
    ]

    private static func nowPlaying(_ index: Int) -> TracksideSpeaker.NowPlaying {
        let song = songs[index]
        return TracksideSpeaker.NowPlaying(
            title: song.title, artist: song.artist, album: "Coastline", artworkID: "cover\(index)",
            durationMS: song.seconds * 1_000, itemID: "item\(index)", origin: .queue
        )
    }

    final class Service: SpeakerService {
        private struct State {
            var speaker: TracksideSpeaker
            var index = 0
            var commands = 0
        }

        private let state: Mutex<State>
        private let isOffline: Bool

        init(mode: String) {
            isOffline = mode == "offline"
            let speaker = TracksideSpeaker(
                id: SpeakerPlayerDemo.speakerID, name: "Kitchen", manufacturer: "Sonos", model: "Era 100",
                availability: mode == "offline" ? .unavailable : .available,
                capabilities: [.play, .pause, .nextPrevious, .seek, .volume, .mute, .power, .shuffle, .repeatMode, .queue, .stop, .group],
                powered: true, volume: 35, muted: false, canGroupWith: [],
                playback: TracksideSpeaker.Playback(state: mode == "paused" ? .paused : .playing, positionMS: 84_000, positionAt: .now, shuffle: false, repeatMode: .off),
                nowPlaying: SpeakerPlayerDemo.nowPlaying(0),
                context: TracksideSpeaker.Context(kind: .album, name: "Coastline"),
                revision: 1
            )
            state = Mutex(State(speaker: speaker))
        }

        func speakers(ifNoneMatch etag: String?) async throws -> TracksideSpeakersAnswer {
            .changed(TracksideSpeakerList(speakers: [state.withLock { $0.speaker }]), etag: nil, serverDate: .now)
        }

        func speaker(id: String) async throws -> TracksideSpeaker {
            state.withLock { $0.speaker }
        }

        func speakerQueue(id: String, cursor: String?, limit: Int) async throws -> TracksideSpeakerQueue {
            try await Task.sleep(for: .milliseconds(250))
            let index = state.withLock { $0.index }
            let items: [[String: Any]] = SpeakerPlayerDemo.songs.indices.map { i in
                let song = SpeakerPlayerDemo.songs[i]
                return ["index": i, "item_id": "item\(i)", "title": song.title, "artist": song.artist, "album": "Coastline", "duration_ms": song.seconds * 1_000, "artwork_id": "cover\(i)"]
            }
            let data = try JSONSerialization.data(withJSONObject: ["id": id, "current_index": index, "items": items])
            return try TracksideJSON.decoder.decode(TracksideSpeakerQueue.self, from: data)
        }

        func control(speaker id: String, _ action: TracksideSpeakerAction, retryKey: String?) async throws -> TracksideSpeakerCommand {
            try await answer { state in
                switch action {
                case .next, .previous, .jump:
                    let count = SpeakerPlayerDemo.songs.count
                    switch action {
                    case .next: state.index = (state.index + 1) % count
                    case .previous: state.index = (state.index + count - 1) % count
                    case .jump(let itemID): state.index = Int(itemID.dropFirst("item".count)) ?? state.index
                    default: break
                    }
                    state.speaker.nowPlaying = SpeakerPlayerDemo.nowPlaying(state.index)
                    if var playback = state.speaker.playback {
                        playback.positionMS = 0
                        playback.positionAt = .now
                        playback.state = .playing
                        state.speaker.playback = playback
                    }
                default:
                    state.speaker = state.speaker.expecting(action, at: .now)
                }
            }
        }

        func change(speaker id: String, _ change: TracksideSpeakerChange, retryKey: String?) async throws -> TracksideSpeakerCommand {
            try await answer { $0.speaker = $0.speaker.expecting(change) }
        }

        func group(speaker id: String, with memberIDs: [String], retryKey: String?) async throws -> TracksideSpeakerCommand {
            try await answer { _ in }
        }

        func ungroup(speaker id: String, retryKey: String?) async throws -> TracksideSpeakerCommand {
            try await answer { _ in }
        }

        func play(on id: String, _ request: TracksideSpeakerPlayRequest, key: String) async throws -> TracksideSpeakerCommand {
            try await answer { _ in }
        }

        func transfer(from id: String, to target: String, keepPlayingHere: Bool, key: String) async throws -> TracksideSpeakerCommand {
            try await answer { _ in }
        }

        /// The speaker as the command leaves it, a beat later, as a server answers.
        private func answer(_ apply: (inout State) -> Void) async throws -> TracksideSpeakerCommand {
            try await Task.sleep(for: .milliseconds(300))
            if isOffline { throw URLError(.cannotConnectToHost) }
            return state.withLock { state in
                apply(&state)
                state.commands += 1
                state.speaker.revision += 1
                return TracksideSpeakerCommand(commandID: "demo\(state.commands)", settleBy: .now.addingTimeInterval(1), speaker: state.speaker)
            }
        }
    }
}
#endif
