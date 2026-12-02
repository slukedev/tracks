import Foundation
import MusicKit
import TracksCore

/// Music services as places in Play From: a song plays from a service that has it when the
/// service comes before every copy of yours that can play now, through the server's relay.
/// Its matches are looked up on the service by name and kept, so a song is asked for once.
extension AppModel {
    /// How long a service is given to say it has a song before it's passed over.
    static let serviceLookup: Duration = .milliseconds(2_500)

    var serviceMatches: ServiceMatches { ServiceLookup.matches(for: streaming) }

    /// The services to try a song on first, in Play From order: empty when a copy of yours
    /// comes first, so it plays at once without asking anyone.
    func servicesFirst(for song: HistorySong) -> [ServiceStreamer] {
        guard !isDemoLaunch else { return [] }
        let streamers = streaming.streamers
        guard !streamers.isEmpty else { return [] }
        let playable = copies(of: song, catalog: nil).filter(\.canPlay).map(\.place)
        return ServiceFirst.streamers(order: yourMusic.playFromOrder, playable: playable, streamers: streamers)
    }

    /// Whether a music service would play the song before any copy of yours: then it's the
    /// service's to keep, and the server isn't asked to fetch it.
    func playsFromService(title: String, artist: String) -> Bool {
        !servicesFirst(for: HistorySong(songID: "", title: title, artistName: artist)).isEmpty
    }

    /// The queue as it plays through a relay, when Play From puts a service before the copy of
    /// yours the asked-for song would play from and the service has it. Nil plays it as before.
    func serviceQueue(for request: PlayRequest, context: PlayContext) async -> PlayRequest? {
        guard let (songs, start) = Self.songs(in: request), songs.indices.contains(start) else { return nil }
        let first = servicesFirst(for: songs[start])
        guard !first.isEmpty else { return nil }
        let matches = serviceMatches
        var lead: (streamer: ServiceStreamer, track: TracksideCatalogTrack)?
        for streamer in first {
            let song = songs[start]
            if let track = await Self.within(Self.serviceLookup, { await matches.find(streamer, title: song.title, artist: song.artistName) }) ?? nil {
                lead = (streamer, track)
                break
            }
        }
        guard let lead else { return nil }
        let serverID = lead.streamer.serverID
        // A long queue keeps the songs around the one asked for, as the relay takes them.
        let limit = TracksideSpeakerPlayRequest.itemLimit
        let from = max(0, min(start - limit / 4, songs.count - limit))
        let window = Array(songs[from..<min(songs.count, from + limit)])
        let others = await relayEntries(for: window, on: serverID, skipping: start - from)
        var entries: [RelayEntry] = []
        var startIndex = 0
        for (offset, entry) in others.enumerated() {
            if offset == start - from {
                startIndex = entries.count
                entries.append(RelayEntry(lead.track))
            } else if let entry {
                entries.append(entry)
            }
        }
        return .relay(RelayQueue(serverID: serverID, entries: entries, start: startIndex, context: RelayPlayerEngine.speakerContext(context)))
    }

    /// Each song as the relay on `serverID` plays it: from that server's services where Play
    /// From puts them first and they have it, otherwise that server's own copy. Nil for a song
    /// it can't play, which the queue leaves out. Looked up a few at a time, within the
    /// lookup's time; a song not answered by then plays from your copy or is left out.
    func relayEntries(for songs: [HistorySong], on serverID: String, skipping skipped: Int? = nil) async -> [RelayEntry?] {
        let matches = serviceMatches
        let plans: [(song: HistorySong, streamers: [ServiceStreamer], own: RelayEntry?)] = songs.map { song in
            let own = yourMusic.index.tracks(withIdentity: SongIdentity.key(title: song.title, artistName: song.artistName))
                .lazy.compactMap { RelayEntry($0, on: serverID) }.first
            return (song, servicesFirst(for: song).filter { $0.serverID == serverID }, own)
        }
        let lookups = plans.enumerated().map { index, plan in
            (title: plan.song.title, artist: plan.song.artistName, streamers: index == skipped ? [] : plan.streamers)
        }
        let found: [Int: TracksideCatalogTrack] = await Self.within(Self.serviceLookup) {
            await Self.lookUp(lookups, in: matches)
        } ?? [:]
        return plans.enumerated().map { index, plan in
            if let track = found[index] { return RelayEntry(track) }
            return plan.own
        }
    }

    /// Each song looked up on its services in turn, four songs at a time.
    nonisolated private static func lookUp(_ lookups: [(title: String, artist: String, streamers: [ServiceStreamer])], in matches: ServiceMatches) async -> [Int: TracksideCatalogTrack] {
        await withTaskGroup(of: (Int, TracksideCatalogTrack?).self) { group in
            var pending = lookups.indices.filter { !lookups[$0].streamers.isEmpty }[...]
            var answers: [Int: TracksideCatalogTrack] = [:]
            func add() {
                guard let index = pending.popFirst() else { return }
                let lookup = lookups[index]
                group.addTask {
                    for streamer in lookup.streamers {
                        if let track = await matches.find(streamer, title: lookup.title, artist: lookup.artist) { return (index, track) }
                    }
                    return (index, nil)
                }
            }
            for _ in 0..<4 { add() }
            for await (index, track) in group {
                if let track { answers[index] = track }
                add()
            }
            return answers
        }
    }

    /// Whether a live mix's song can play on the relay on `serverID` without a wait: that
    /// server has a copy, or one of its services comes first in Play From and may have it.
    func relayPlays(_ song: MixSong, on serverID: String) -> Bool {
        let history = HistorySong(song)
        if servicesFirst(for: history).contains(where: { $0.serverID == serverID }) { return true }
        return yourMusic.index.tracks(withIdentity: SongIdentity.key(title: song.title, artistName: song.artistName))
            .contains { RelayEntry($0, on: serverID) != nil && yourMusic.isPlayable($0) }
    }

    /// The songs a request names, for a lookup by name. Nil for what plays as it is: an album,
    /// playlist or station from Apple Music, and a relay's own queue.
    private static func songs(in request: PlayRequest) -> (songs: [HistorySong], start: Int)? {
        switch request {
        case .local(let tracks, let start): (tracks.map(HistorySong.init), start)
        case .songs(let songs, let start): (songs.map { HistorySong(songID: $0.id.rawValue, title: $0.title, artistName: $0.artistName, albumTitle: $0.albumTitle) }, start)
        case .history(let songs, let start): (songs, start)
        case .album, .playlist, .station, .demoStation, .relay: nil
        }
    }

    /// The body's answer, or nil when it takes longer than `limit`.
    nonisolated private static func within<Value: Sendable>(_ limit: Duration, _ body: @escaping @Sendable () async -> Value) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask { await body() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// The matches kept for this run, and on disk between runs.
@MainActor
private enum ServiceLookup {
    private static var shared: ServiceMatches?

    static func matches(for catalog: StreamingCatalog) -> ServiceMatches {
        if let shared { return shared }
        let file = URL.cachesDirectory.appending(path: "ServiceMatches.json")
        let made = ServiceMatches(file: file) { [weak catalog] query, streamer in
            guard let client = await MainActor.run(body: { catalog?.client(for: streamer.serverID) }) else { return [] }
            return try await client.searchCatalog(query, types: [.track], services: [streamer.serviceID], limit: 8).tracks
        }
        shared = made
        return made
    }
}
