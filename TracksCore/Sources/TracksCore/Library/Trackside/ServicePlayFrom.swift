import Foundation
import Synchronization

/// One music service on one server that plays here now, through that server's relay.
public struct ServiceStreamer: Hashable, Sendable {
    public let serverID: String
    public let serviceID: String
    /// Its place in Play From: one per kind, however many servers have it.
    public let kind: String

    public init(serverID: String, serviceID: String, kind: String) {
        self.serverID = serverID
        self.serviceID = serviceID
        self.kind = kind
    }
}

/// Where a service stands for playing, as Play From shows it.
public enum ServiceStanding: Sendable, Hashable {
    case ready
    /// Its account needs signing in again, on the server.
    case signedOut
    /// Set up on the server's Music Assistant, but not shared with the user Trackside uses.
    case notShared
    /// The server can't reach it, or can't play it on this device.
    case unavailable

    /// The word next to its name; none while it's ready.
    public var word: String? {
        switch self {
        case .ready: nil
        case .signedOut: String(localized: "Signed Out")
        case .notShared: String(localized: "Not Shared")
        case .unavailable: String(localized: "Unavailable")
        }
    }

    /// Which of two servers' says most: ready, then what the owner can fix, then out of reach.
    var rank: Int {
        switch self {
        case .ready: 0
        case .notShared, .signedOut: 1
        case .unavailable: 2
        }
    }

    /// What to do about it, in one line.
    public func help(_ name: String) -> String? {
        switch self {
        case .ready: nil
        case .signedOut: String(localized: "Sign in to \(name) again on your server.")
        case .notShared: String(localized: "Share \(name) with Trackside's user in Music Assistant.")
        case .unavailable: String(localized: "Your server can't reach \(name) right now.")
        }
    }
}

/// A service as a place in Play From.
public struct ServicePlace: Hashable, Sendable, Identifiable {
    public let kind: String
    public let name: String
    public let logoKey: String?
    public let standing: ServiceStanding

    public var id: String { kind }
    public var place: PlayFromPlace { .service(kind) }
}

extension TracksideCatalogService {
    /// Its kind, as Play From keeps it: its logo key, or its id where it has none.
    public var placeKind: String {
        guard let logoKey, !logoKey.isEmpty else { return id }
        return logoKey.lowercased()
    }
}

extension StreamingCatalog {
    /// Each service on each server that plays here now: signed in, reached, and through a
    /// relay this device may use.
    public var streamers: [ServiceStreamer] {
        serverIDs.flatMap { serverID -> [ServiceStreamer] in
            guard canPlayHere(serverID), states[serverID] == .ok else { return [] }
            return (services[serverID] ?? []).filter(\.isSignedIn).map { ServiceStreamer(serverID: serverID, serviceID: $0.id, kind: $0.placeKind) }
        }
    }

    /// The services as places in Play From, one per kind. One that's signed out or out of
    /// reach stays, saying so, so the order keeps it; a kind ready on any server is ready.
    public var servicePlaces: [ServicePlace] {
        var places: [ServicePlace] = []
        for serverID in serverIDs {
            for service in services[serverID] ?? [] {
                let standing = standing(of: service, on: serverID)
                let place = ServicePlace(kind: service.placeKind, name: service.name.isEmpty ? service.placeKind : service.name, logoKey: service.logoKey, standing: standing)
                if let index = places.firstIndex(where: { $0.kind == place.kind }) {
                    if standing.rank < places[index].standing.rank { places[index] = place }
                } else {
                    places.append(place)
                }
            }
        }
        return places
    }

    public func standing(of service: TracksideCatalogService, on serverID: String) -> ServiceStanding {
        if states[serverID] == .unavailable || !canPlayHere(serverID) { return .unavailable }
        switch service.account.state {
        case .ok: return .ready
        case .signedOut: return .signedOut
        case .notShared: return .notShared
        case .error, .unavailable, .unknown: return .unavailable
        }
    }
}

/// Which services a song is looked up on before its own copies, by Play From's order.
public enum ServiceFirst {
    /// The streamers to ask for a song, in order, before the first copy of yours that can play
    /// now. Empty when a copy of yours comes first, so it plays at once without a lookup.
    /// - Parameters:
    ///   - playable: the places of your copies that can play now.
    ///   - picked: a service's song picked on that service: it starts at its own place, and
    ///     services above it don't come first.
    ///   - server: the server to try first where more than one has a service: the chosen
    ///     speaker's, so its queue plays there.
    public static func streamers(order: PlayFromOrder, playable: [PlayFromPlace], streamers: [ServiceStreamer], picked kind: String? = nil, preferring server: String? = nil) -> [ServiceStreamer] {
        guard !streamers.isEmpty else { return [] }
        let byKind = Dictionary(grouping: streamers, by: \.kind)
        var present = playable + byKind.keys.sorted().map(PlayFromPlace.service)
        if let kind { present.append(.service(kind)) }
        var ranked = order.arranged(present)
        if let kind, let at = ranked.firstIndex(of: .service(kind)) {
            ranked = ranked.enumerated().filter { index, place in
                if case .service = place { return index >= at }
                return true
            }.map(\.element)
        }
        var asked: [ServiceStreamer] = []
        for place in ranked {
            guard case .service(let kind) = place else { break }
            let same = byKind[kind] ?? []
            asked += same.filter { $0.serverID == server } + same.filter { $0.serverID != server }
        }
        return asked
    }
}

/// A service's song that is the same song as one asked for, by identity, from one search of
/// that service. Answers are kept in memory and in a small file (refs and titles, never audio),
/// misses for less time, so a song isn't asked for again each time it plays. A search that
/// fails isn't kept: the service is asked again next time.
public actor ServiceMatches {
    public typealias Search = @Sendable (_ query: String, _ streamer: ServiceStreamer) async throws -> [TracksideCatalogTrack]

    private struct Answer: Codable {
        var track: TracksideCatalogTrack?
        var at: Date
    }

    private let search: Search
    private let file: URL?
    private let now: @Sendable () -> Date
    private var kept: [String: Answer] = [:]
    private var order: [String] = []
    private var loaded: Bool
    private var saving: Task<Void, Never>?
    /// The songs found, by key, readable without waiting on the actor: for Get, which asks
    /// it of every row it draws.
    private nonisolated let found = Mutex<[String: Date]>([:])

    static let limit = 2_000
    static let foundFor: TimeInterval = 7 * 24 * 3_600
    static let missingFor: TimeInterval = 24 * 3_600

    public init(file: URL? = nil, now: @escaping @Sendable () -> Date = { .now }, search: @escaping Search) {
        self.search = search
        self.file = file
        self.now = now
        loaded = file == nil
    }

    /// The match kept from before, without asking: `.some(nil)` when the service has no such
    /// song, nil when nothing fresh is kept.
    public func known(_ streamer: ServiceStreamer, identity: String) -> TracksideCatalogTrack?? {
        load()
        guard let answer = kept[key(streamer, identity)] else { return nil }
        let age = now().timeIntervalSince(answer.at)
        return age < (answer.track == nil ? Self.missingFor : Self.foundFor) ? .some(answer.track) : nil
    }

    /// The first of `streamers` known to have the song, without asking: `.some(nil)` when
    /// every one is known not to, nil when one before any found isn't known yet.
    public func knownFirst(_ streamers: [ServiceStreamer], identity: String) -> TracksideCatalogTrack?? {
        for streamer in streamers {
            switch known(streamer, identity: identity) {
            case .some(.some(let track)): return .some(track)
            case .some(.none): continue
            case .none: return nil
            }
        }
        return .some(nil)
    }

    /// Whether one of `streamers` is known to have the song, at once and from any thread. A
    /// song never asked for isn't.
    public nonisolated func hasFound(_ identity: String, on streamers: [ServiceStreamer]) -> Bool {
        let now = now()
        return found.withLock { found in
            streamers.contains { found[key($0, identity)].map { now.timeIntervalSince($0) < Self.foundFor } ?? false }
        }
    }

    /// Reads what's kept on disk, so ``hasFound(_:on:)`` knows it before the first lookup.
    public func prepare() {
        load()
    }

    /// Each song's first match on its streamers, in their order, `width` songs at a time.
    /// - Returns: the matches by the songs' indices; a song none of them has is left out.
    public func firstMatches(_ songs: [(title: String, artist: String, streamers: [ServiceStreamer])], width: Int = 4) async -> [Int: TracksideCatalogTrack] {
        await withTaskGroup(of: (Int, TracksideCatalogTrack?).self) { group in
            var pending = songs.indices.filter { !songs[$0].streamers.isEmpty }[...]
            var answers: [Int: TracksideCatalogTrack] = [:]
            func add() {
                guard let index = pending.popFirst() else { return }
                let song = songs[index]
                group.addTask {
                    for streamer in song.streamers {
                        if let track = await self.find(streamer, title: song.title, artist: song.artist) { return (index, track) }
                    }
                    return (index, nil)
                }
            }
            for _ in 0..<max(1, width) { add() }
            for await (index, track) in group {
                if let track { answers[index] = track }
                add()
            }
            return answers
        }
    }

    /// The service's playable song with this identity, asking it when nothing is kept.
    public func find(_ streamer: ServiceStreamer, title: String, artist: String) async -> TracksideCatalogTrack? {
        let identity = SongIdentity.key(title: title, artistName: artist)
        if let known = known(streamer, identity: identity) { return known }
        guard let tracks = try? await search("\(title) \(artist)", streamer) else { return nil }
        let found = tracks.first { track in
            track.serviceID == streamer.serviceID && track.isPlayable
                && (track.songKey == identity || SongIdentity.key(title: track.title, artistName: track.artistLine) == identity)
        }
        keep(found, for: key(streamer, identity))
        return found
    }

    private nonisolated func key(_ streamer: ServiceStreamer, _ identity: String) -> String {
        "\(streamer.serverID) \(streamer.serviceID) \(identity)"
    }

    private func keep(_ track: TracksideCatalogTrack?, for key: String) {
        let at = now()
        if kept.updateValue(Answer(track: track, at: at), forKey: key) == nil { order.append(key) }
        found.withLock { $0[key] = track == nil ? nil : at }
        if order.count > Self.limit {
            let gone = order.prefix(order.count - Self.limit)
            for key in gone { kept[key] = nil }
            found.withLock { found in gone.forEach { found[$0] = nil } }
            order.removeFirst(gone.count)
        }
        save()
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let file, let data = try? Data(contentsOf: file),
              let read = try? JSONDecoder().decode([String: Answer].self, from: data)
        else { return }
        let at = now()
        for (key, answer) in read where kept[key] == nil {
            let fresh = at.timeIntervalSince(answer.at) < (answer.track == nil ? Self.missingFor : Self.foundFor)
            if fresh {
                kept[key] = answer
                order.append(key)
            }
        }
        let foundNow = kept.compactMapValues { $0.track == nil ? nil : $0.at }
        found.withLock { $0.merge(foundNow) { kept, _ in kept } }
    }

    /// Written a moment after the last change, so a queue's lookups write once.
    private func save() {
        guard let file else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            await self.write(to: file)
        }
    }

    private func write(to file: URL) {
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Writes what's kept now, for tests and before the app goes away.
    public func flush() {
        saving?.cancel()
        if let file { write(to: file) }
    }
}

/// The service that plays the song asked for, every service asked at once with one limit
/// on the wait, so a second service doesn't add its own.
public enum ServiceLead {
    /// The first of `streamers`, in their order, with the song. One lower down is taken once
    /// every one above it has said no; at `limit`, the best found so far.
    public static func find(
        _ streamers: [ServiceStreamer],
        within limit: Duration,
        find: @escaping @Sendable (ServiceStreamer) async -> TracksideCatalogTrack?
    ) async -> (streamer: ServiceStreamer, track: TracksideCatalogTrack)? {
        guard !streamers.isEmpty else { return nil }
        enum Event: Sendable {
            case answer(Int, TracksideCatalogTrack?)
            case timeUp
        }
        return await withTaskGroup(of: Event.self) { group in
            for (index, streamer) in streamers.enumerated() {
                group.addTask { .answer(index, await find(streamer)) }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return .timeUp
            }
            var answers: [Int: TracksideCatalogTrack?] = [:]
            func best(waiting: Bool) -> (streamer: ServiceStreamer, track: TracksideCatalogTrack)?? {
                for index in streamers.indices {
                    guard let answer = answers[index] else {
                        if waiting { return nil }
                        continue
                    }
                    if let track = answer { return .some((streamers[index], track)) }
                }
                return waiting && answers.count < streamers.count ? nil : .some(nil)
            }
            defer { group.cancelAll() }
            for await event in group {
                switch event {
                case .answer(let index, let track):
                    answers[index] = track
                    if let decided = best(waiting: true) { return decided }
                case .timeUp:
                    return best(waiting: false) ?? nil
                }
            }
            return best(waiting: false) ?? nil
        }
    }
}

/// How a queue starts through a relay before every song in it is looked up: the songs known
/// now play at once, and those after the first that isn't are looked up while it plays and
/// join its end, in order.
public enum ServiceQueueSplit {
    /// - Parameters:
    ///   - count: how many songs the queue has.
    ///   - start: the song asked for, played as `lead`.
    ///   - known: each other song as it plays now: `.some(entry)`, `.some(nil)` when nothing
    ///     can play it, nil when it needs looking up.
    /// - Returns: the queue to start, where in it `lead` is, and the songs left to look up.
    ///   Songs before `start` that need looking up are left out: they'd join after it.
    public static func split<Entry>(count: Int, start: Int, lead: Entry, known: (Int) -> Entry??) -> (entries: [Entry], start: Int, pending: Range<Int>) {
        var entries: [Entry] = []
        for index in 0..<start {
            if case .some(.some(let entry)) = known(index) { entries.append(entry) }
        }
        let leadAt = entries.count
        entries.append(lead)
        var index = start + 1
        while index < count, let answer = known(index) {
            if let entry = answer { entries.append(entry) }
            index += 1
        }
        return (entries, leadAt, index..<max(index, count))
    }
}
