import Foundation

/// What a search covers under the source filter: Apple Music, your library (all of it or one
/// source's), and the music services on your servers (all of them or one server's).
public struct ServiceSearchScope: Equatable, Sendable {
    public enum Library: Equatable, Sendable {
        case off
        case all
        case only(SourceID)
    }

    public enum Services: Equatable, Sendable {
        case off
        case all
        case server(String)
    }

    public var appleMusic: Bool
    public var library: Library
    public var services: Services

    public init(appleMusic: Bool, library: Library, services: Services) {
        self.appleMusic = appleMusic
        self.library = library
        self.services = services
    }

    /// The scope of the filter as it applies, among the sources added that can play.
    public init(_ selection: SourceSelection, sources: [SourceID]) {
        switch selection {
        case .all:
            self.init(
                appleMusic: sources.contains(.appleMusic),
                library: sources.contains { $0 == .device || $0.isServer } ? .all : .off,
                services: .all
            )
        case .only(.appleMusic):
            self.init(appleMusic: true, library: .off, services: .off)
        case .only(.device):
            self.init(appleMusic: false, library: .only(.device), services: .off)
        case .only(.server(let id)):
            self.init(appleMusic: false, library: .only(.server(id)), services: .server(id))
        case .only(.unknown):
            self.init(appleMusic: false, library: .off, services: .off)
        }
    }

    /// Whether a song of your library belongs in the results.
    public func includes(_ track: LocalTrack) -> Bool {
        switch library {
        case .off: false
        case .all: true
        case .only(.device): !track.isFromServer
        case .only(.server(let id)): track.serverID == id
        case .only: false
        }
    }

    /// The services to ask, of the ones that can be searched: those covered, on servers whose
    /// services this device can play.
    public func services(from searchable: [CatalogServiceAddress], canPlayHere: (String) -> Bool) -> Set<CatalogServiceAddress> {
        Set(searchable.filter { address in
            switch services {
            case .off: false
            case .all: canPlayHere(address.serverID)
            case .server(let id): address.serverID == id && canPlayHere(id)
            }
        })
    }

    // MARK: - Songs

    /// A service's song in the results, or your own copy of it.
    public struct Song<Owned: Sendable>: Sendable {
        public let serverID: String
        public let track: TracksideCatalogTrack
        /// Your own copy, which plays as it does in your library.
        public let owned: Owned?
    }

    /// The services' songs, server by server in `order`, without the ones listed above or by
    /// a server before. See ``CatalogFold``.
    public static func songs<Owned: Sendable>(
        _ answer: CatalogSearchAnswer,
        order: [String],
        listedKeys: Set<String>,
        owned: (_ serverID: String, _ songID: String) -> Owned?
    ) -> [Song<Owned>] {
        var seen = listedKeys
        var songs: [Song<Owned>] = []
        for serverID in order {
            guard let found = answer.found[serverID] else { continue }
            for row in CatalogFold.fold(found.tracks, listedKeys: seen, owned: { owned(serverID, $0) }) {
                switch row {
                case .owned(let copy, let track):
                    songs.append(Song(serverID: serverID, track: track, owned: copy))
                    if let key = track.songKey { seen.insert(key) }
                case .track(let track):
                    songs.append(Song(serverID: serverID, track: track, owned: nil))
                    if let key = track.songKey { seen.insert(key) }
                }
            }
        }
        return songs
    }

    // MARK: - Room

    /// How many rows each kind of result gets in a list that holds `room` rows in `sections`
    /// sections: a few each first, so no kind is crowded out, then the rest in order. A kind
    /// with nothing found takes no section.
    public static func allot(_ wanted: [Int], room: Int, sections: Int = .max, floor: Int = 2) -> [Int] {
        var given = Array(repeating: 0, count: wanted.count)
        var left = max(0, room)
        var open = 0
        var counted: [Int] = []
        for (index, want) in wanted.enumerated() where want > 0 && open < sections {
            counted.append(index)
            open += 1
        }
        for index in counted where left > 0 {
            let share = min(wanted[index], floor, left)
            given[index] = share
            left -= share
        }
        for index in counted where left > 0 {
            let more = min(wanted[index] - given[index], left)
            given[index] += more
            left -= more
        }
        return given
    }
}
