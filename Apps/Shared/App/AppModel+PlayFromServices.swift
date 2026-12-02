import Foundation
import MusicKit
import TracksCore

/// Music services as places in Play From: a song plays from a service that has it when the
/// service comes before every copy of yours that can play now, through the server's relay.
/// Its matches are looked up on the service by name and kept, so a song is asked for once.
extension AppModel {
    /// How long the services together are given to say they have the song asked for before
    /// it plays from your copy instead.
    static let serviceLookup: Duration = .milliseconds(2_500)
    /// How long the rest of a queue's songs are looked up for, while its first ones play.
    static let queueLookup: Duration = .seconds(20)

    var serviceMatches: ServiceMatches { ServiceLookup.matches(for: streaming) }

    /// The services to try a song on first, in Play From order: empty when a copy of yours
    /// comes first, so it plays at once without asking anyone. The chosen speaker's server
    /// is tried first where more than one has a service, so the queue can play there.
    func servicesFirst(for song: HistorySong) -> [ServiceStreamer] {
        guard !isDemoLaunch else { return [] }
        let streamers = streaming.streamers
        guard !streamers.isEmpty else { return [] }
        let playable = copies(of: song, catalog: nil).filter(\.canPlay).map(\.place)
        return ServiceFirst.streamers(order: yourMusic.playFromOrder, playable: playable, streamers: streamers, preferring: controlledSpeaker?.serverID)
    }

    /// Whether a music service plays the song before any copy of yours and is known to have
    /// it: then it's the service's to keep, and Get isn't offered. A song no service has been
    /// found to have keeps Get. Cheap, as Get asks it of every row it draws: your copies are
    /// only looked at once a service is known to have the song.
    func playsFromService(title: String, artist: String) -> Bool {
        let streamers = streaming.streamers
        guard !isDemoLaunch, !streamers.isEmpty else { return false }
        let identity = SongIdentity.key(title: title, artistName: artist)
        guard serviceMatches.hasFound(identity, on: streamers) else { return false }
        let first = servicesFirst(for: HistorySong(songID: "", title: title, artistName: artist))
        return serviceMatches.hasFound(identity, on: first)
    }

    /// The queue as it plays through a relay, when Play From puts a service before the copy of
    /// yours the asked-for song would play from and the service has it. Nil plays it as before.
    ///
    /// The services are asked for the song at once, with one limit on the wait, and it starts
    /// with the songs known now; those after the first that needs looking up are found while
    /// it plays and join its end.
    func serviceQueue(for request: PlayRequest, context: PlayContext) async -> PlayRequest? {
        guard let (songs, start) = Self.songs(in: request), songs.indices.contains(start) else { return nil }
        let first = servicesFirst(for: songs[start])
        guard !first.isEmpty else { return nil }
        let matches = serviceMatches
        let song = songs[start]
        guard let lead = await ServiceLead.find(first, within: Self.serviceLookup, find: { streamer in
            await matches.find(streamer, title: song.title, artist: song.artistName)
        }) else { return nil }
        let serverID = lead.streamer.serverID
        // A long queue keeps the songs around the one asked for, as the relay takes them.
        let limit = TracksideSpeakerPlayRequest.itemLimit
        let from = max(0, min(start - limit / 4, songs.count - limit))
        let window = Array(songs[from..<min(songs.count, from + limit)])
        let plans = relayPlans(for: window, on: serverID)
        var known: [Int: RelayEntry?] = [:]
        for (index, plan) in plans.enumerated() where index != start - from {
            if plan.streamers.isEmpty {
                known[index] = .some(plan.own)
            } else if let answer = await matches.knownFirst(plan.streamers, identity: SongIdentity.key(title: plan.song.title, artistName: plan.song.artistName)) {
                known[index] = .some(answer.map(RelayEntry.init) ?? plan.own)
            }
        }
        let split = ServiceQueueSplit.split(count: window.count, start: start - from, lead: RelayEntry(lead.track)) { known[$0] }
        var queue = RelayQueue(serverID: serverID, entries: split.entries, start: split.start, context: RelayPlayerEngine.speakerContext(context))
        queue.pending = Array(window[split.pending])
        return .relay(queue)
    }

    /// Each song's services on `serverID` that come first in Play From, and that server's own
    /// copy of it.
    private func relayPlans(for songs: [HistorySong], on serverID: String) -> [(song: HistorySong, streamers: [ServiceStreamer], own: RelayEntry?)] {
        songs.map { song in
            let own = yourMusic.index.tracks(withIdentity: SongIdentity.key(title: song.title, artistName: song.artistName))
                .lazy.compactMap { RelayEntry($0, on: serverID) }.first
            return (song, servicesFirst(for: song).filter { $0.serverID == serverID }, own)
        }
    }

    /// Each song as the relay on `serverID` plays it: from that server's services where Play
    /// From puts them first and they have it, otherwise that server's own copy. Nil for a song
    /// it can't play. Looked up a few at a time; a song not answered within `limit` plays
    /// from that server's copy, or is left out when there's none.
    func relayEntries(for songs: [HistorySong], on serverID: String, within limit: Duration = queueLookup) async -> [RelayEntry?] {
        let matches = serviceMatches
        let plans = relayPlans(for: songs, on: serverID)
        let lookups = plans.map { (title: $0.song.title, artist: $0.song.artistName, streamers: $0.streamers) }
        let found: [Int: TracksideCatalogTrack] = await Self.within(limit) {
            await matches.firstMatches(lookups)
        } ?? [:]
        return plans.enumerated().map { index, plan in
            found[index].map(RelayEntry.init) ?? plan.own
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
        Task { await made.prepare() }
        return made
    }
}
