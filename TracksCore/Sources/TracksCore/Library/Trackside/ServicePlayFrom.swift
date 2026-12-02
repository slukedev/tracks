import Foundation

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
    public static func streamers(order: PlayFromOrder, playable: [PlayFromPlace], streamers: [ServiceStreamer], picked kind: String? = nil) -> [ServiceStreamer] {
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
            asked += byKind[kind] ?? []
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

    private func key(_ streamer: ServiceStreamer, _ identity: String) -> String {
        "\(streamer.serverID) \(streamer.serviceID) \(identity)"
    }

    private func keep(_ track: TracksideCatalogTrack?, for key: String) {
        if kept.updateValue(Answer(track: track, at: now()), forKey: key) == nil { order.append(key) }
        if order.count > Self.limit {
            let gone = order.prefix(order.count - Self.limit)
            for key in gone { kept[key] = nil }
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
