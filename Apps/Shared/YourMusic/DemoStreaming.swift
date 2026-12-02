#if DEBUG
import Foundation
import TracksCore

/// Pretend music services on the sample server, for screenshots: Spotify, signed in and
/// shared, and Tidal, not shared with Trackside's Music Assistant user. Every answer comes
/// from a small list of well-known songs. Nothing plays: the sample server has no relay.
nonisolated struct DemoStreaming: CatalogService {
    /// What the sample server lets this device do with them, as `/me` would say.
    static let features = TracksideMe.Catalog(relay: true)

    static let spotifyID = "demo-spotify"
    static let tidalID = "demo-tidal"

    private struct Song {
        let title: String
        let artist: String
        let album: String
        let year: Int
        let seconds: Int
    }

    private static let songs: [Song] = [
        Song(title: "Halo", artist: "Beyoncé", album: "I Am... Sasha Fierce", year: 2008, seconds: 261),
        Song(title: "Single Ladies (Put a Ring on It)", artist: "Beyoncé", album: "I Am... Sasha Fierce", year: 2008, seconds: 193),
        Song(title: "Crazy in Love", artist: "Beyoncé", album: "Dangerously in Love", year: 2003, seconds: 236),
        Song(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", year: 2020, seconds: 200),
        Song(title: "Save Your Tears", artist: "The Weeknd", album: "After Hours", year: 2020, seconds: 215),
        Song(title: "Levitating", artist: "Dua Lipa", album: "Future Nostalgia", year: 2020, seconds: 203),
        Song(title: "Don't Start Now", artist: "Dua Lipa", album: "Future Nostalgia", year: 2020, seconds: 183),
        Song(title: "bad guy", artist: "Billie Eilish", album: "WHEN WE ALL FALL ASLEEP, WHERE DO WE GO?", year: 2019, seconds: 194),
        Song(title: "Anti-Hero", artist: "Taylor Swift", album: "Midnights", year: 2022, seconds: 200),
        Song(title: "Cruel Summer", artist: "Taylor Swift", album: "Lover", year: 2019, seconds: 178),
        Song(title: "As It Was", artist: "Harry Styles", album: "Harry's House", year: 2022, seconds: 167),
        Song(title: "Watermelon Sugar", artist: "Harry Styles", album: "Fine Line", year: 2019, seconds: 174),
        Song(title: "Get Lucky", artist: "Daft Punk", album: "Random Access Memories", year: 2013, seconds: 369),
        Song(title: "Instant Crush", artist: "Daft Punk", album: "Random Access Memories", year: 2013, seconds: 337),
        Song(title: "Dreams", artist: "Fleetwood Mac", album: "Rumours", year: 1977, seconds: 257),
        Song(title: "Go Your Own Way", artist: "Fleetwood Mac", album: "Rumours", year: 1977, seconds: 223),
        Song(title: "Mr. Brightside", artist: "The Killers", album: "Hot Fuss", year: 2004, seconds: 222),
        Song(title: "Do I Wanna Know?", artist: "Arctic Monkeys", album: "AM", year: 2013, seconds: 272),
        Song(title: "505", artist: "Arctic Monkeys", album: "Favourite Worst Nightmare", year: 2007, seconds: 253),
        Song(title: "Bohemian Rhapsody", artist: "Queen", album: "A Night at the Opera", year: 1975, seconds: 354),
        Song(title: "Rolling in the Deep", artist: "Adele", album: "21", year: 2011, seconds: 228),
        Song(title: "Someone Like You", artist: "Adele", album: "21", year: 2011, seconds: 285),
        Song(title: "Pink + White", artist: "Frank Ocean", album: "Blonde", year: 2016, seconds: 184),
        Song(title: "Nights", artist: "Frank Ocean", album: "Blonde", year: 2016, seconds: 307),
        Song(title: "Motion Sickness", artist: "Phoebe Bridgers", album: "Stranger in the Alps", year: 2017, seconds: 230),
        Song(title: "Kill Bill", artist: "SZA", album: "SOS", year: 2022, seconds: 153),
    ]

    /// Playlists, by name, owner and the songs in them.
    private static let playlistSongs: [(name: String, owner: String, songs: [Int])] = [
        ("Today's Top Hits", "Spotify", [3, 5, 8, 10, 25, 4, 6]),
        ("All Out 2010s", "Spotify", [0, 1, 12, 17, 20, 21, 7]),
        ("Late Night Drive", "Spotify", [3, 13, 22, 23, 17, 4]),
        ("Chill Vibes", "Spotify", [22, 24, 14, 11, 21]),
        ("This Is Beyoncé", "Spotify", [0, 1, 2]),
        ("Rock Classics", "Spotify", [19, 14, 15, 16, 17, 18]),
    ]

    private static let stations = ["Beyoncé Radio", "Daft Punk Radio", "Indie Mix"]

    // MARK: - Answers

    func catalogServices() async throws -> TracksideCatalogServiceList {
        let json = """
        {"state": "ok", "services": [
          {"id": "\(Self.spotifyID)", "name": "Spotify", "logo_key": "spotify", "quality": "high",
           "capabilities": ["search", "library", "playlists", "radio", "similar", "top_tracks", "recommendations"],
           "account": {"state": "ok"}},
          {"id": "\(Self.tidalID)", "name": "Tidal", "logo_key": "tidal", "quality": "lossless",
           "capabilities": ["search", "library", "playlists", "top_tracks"],
           "account": {"state": "not_shared", "detail": "It is shared with nobody (private); share it with trackside in Music Assistant."}}
        ]}
        """
        return try TracksideJSON.decoder.decode(TracksideCatalogServiceList.self, from: Data(json.utf8))
    }

    func searchCatalog(_ query: String, types: [TracksideClient.CatalogType], services: [String], limit: Int) async throws -> TracksideCatalogSearch {
        let words = StatsCalculator.folded(query)
        func matches(_ text: String) -> Bool { StatsCalculator.folded(text).contains(words) }
        let found = Self.songs.indices.filter { index in
            let song = Self.songs[index]
            return matches(song.title) || matches(song.artist) || matches(song.album)
        }
        let albumNames = Self.unique(found.map { Self.songs[$0].album })
        let artistNames = Self.unique(found.map { Self.songs[$0].artist })
        let playlists = Self.playlistSongs.indices.filter { index in
            let playlist = Self.playlistSongs[index]
            return matches(playlist.name) || playlist.songs.contains(where: found.contains)
        }
        return TracksideCatalogSearch(
            tracks: Array(found.prefix(limit).map(Self.track)),
            albums: Array(albumNames.prefix(limit).compactMap(Self.album)),
            artists: Array(artistNames.prefix(limit).map(Self.artist)),
            playlists: Array(playlists.prefix(limit).map(Self.playlist)),
            services: [TracksideCatalogSearch.Answer(id: Self.spotifyID, state: .ok)]
        )
    }

    func catalogItem(_ ref: String, cursor: String?, limit: Int?) async throws -> TracksideCatalogItem {
        let parts = ref.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { throw TracksideError.notFound }
        let key = parts[2]
        switch parts[1] {
        case "track":
            guard let index = Int(key), Self.songs.indices.contains(index) else { throw TracksideError.notFound }
            return .track(Self.track(index))
        case "album":
            guard let album = Self.album(named: key) else { throw TracksideError.notFound }
            let tracks = Self.songs.indices.filter { Self.songs[$0].album == key }.enumerated().map { number, index in
                var track = Self.track(index)
                track.trackNumber = number + 1
                return track
            }
            return .album(album, tracks: tracks)
        case "artist":
            let indices = Self.songs.indices.filter { Self.songs[$0].artist == key }
            guard !indices.isEmpty else { throw TracksideError.notFound }
            let albums = Self.unique(indices.map { Self.songs[$0].album }).compactMap(Self.album)
            return .artist(Self.artist(key), topTracks: indices.map(Self.track), albums: albums)
        case "playlist":
            guard let index = Int(key), Self.playlistSongs.indices.contains(index) else { throw TracksideError.notFound }
            return .playlist(Self.playlist(index), tracks: Self.playlistSongs[index].songs.map(Self.track), nextCursor: nil)
        case "radio":
            guard let index = Int(key), let radio = Self.radio(index) else { throw TracksideError.notFound }
            return .radio(radio)
        default:
            throw TracksideError.notFound
        }
    }

    func catalogLibrary(service id: String, kind: TracksideCatalogLibraryPage.Kind, cursor: String?, limit: Int) async throws -> TracksideCatalogLibraryPage {
        guard id == Self.spotifyID else { throw TracksideError.notFound }
        let items: [[String: Any]]
        switch kind {
        case .playlist: items = [2, 3, 5].map { Self.json(.playlist(Self.playlist($0))) }
        case .album: items = ["After Hours", "Blonde", "Rumours", "AM"].compactMap(Self.album).map { Self.json(.album($0)) }
        case .artist: items = ["Frank Ocean", "Phoebe Bridgers", "Daft Punk"].map { Self.json(.artist(Self.artist($0))) }
        case .track: items = [0, 12, 22].map { Self.json(.track(Self.track($0))) }
        }
        let data = try JSONSerialization.data(withJSONObject: ["items": items])
        return try TracksideJSON.decoder.decode(TracksideCatalogLibraryPage.self, from: data)
    }

    func catalogRecommendations(services: [String], limit: Int) async throws -> TracksideCatalogRecommendations {
        let shelves = [
            TracksideCatalogShelf(id: "made-for-you", serviceID: Self.spotifyID, title: "Made For You", items: Self.some([
                .playlist(Self.playlist(2)),
                Self.radio(0).map(TracksideCatalogPick.radio),
                .playlist(Self.playlist(3)),
                Self.radio(1).map(TracksideCatalogPick.radio),
                .playlist(Self.playlist(0)),
                Self.radio(2).map(TracksideCatalogPick.radio),
            ])),
            TracksideCatalogShelf(id: "jump-back-in", serviceID: Self.spotifyID, title: "Jump Back In", subtitle: "Your recent rotation", layout: .timeline, items: Self.some([
                Self.album(named: "After Hours").map(TracksideCatalogPick.album),
                .track(Self.track(0)),
                .artist(Self.artist("Frank Ocean")),
                Self.album(named: "Random Access Memories").map(TracksideCatalogPick.album),
                .playlist(Self.playlist(5)),
                Self.album(named: "Rumours").map(TracksideCatalogPick.album),
            ])),
            TracksideCatalogShelf(id: "recommended-songs", serviceID: Self.spotifyID, title: "Recommended Songs", items: [24, 17, 25, 9, 13, 23, 11, 6].map { .track(Self.track($0)) }),
            // The service's own recently played, which Play leaves out.
            TracksideCatalogShelf(id: "recently-played", serviceID: Self.spotifyID, title: "Recently Played", items: [3, 5].map { .track(Self.track($0)) }),
        ]
        return TracksideCatalogRecommendations(
            isComplete: true,
            services: [TracksideCatalogSearch.Answer(id: Self.spotifyID, state: .ok)],
            shelves: shelves.map { shelf in
                var shelf = shelf
                shelf.items = Array(shelf.items.prefix(limit))
                return shelf
            }
        )
    }

    // MARK: - Items

    private static func track(_ index: Int) -> TracksideCatalogTrack {
        let song = songs[index]
        var track = TracksideCatalogTrack(
            ref: "demo:track:\(index)",
            serviceID: spotifyID,
            title: song.title,
            artist: song.artist,
            artists: [TracksideCatalogCredit(name: song.artist, ref: "demo:artist:\(song.artist)")],
            album: song.album,
            albumRef: "demo:album:\(song.album)",
            durationMS: song.seconds * 1_000
        )
        track.quality = .high
        return track
    }

    private static func album(named name: String) -> TracksideCatalogAlbum? {
        let tracks = songs.filter { $0.album == name }
        guard let first = tracks.first else { return nil }
        var album = TracksideCatalogAlbum(ref: "demo:album:\(name)", serviceID: spotifyID, name: name, artist: first.artist, year: first.year, trackCount: tracks.count)
        album.artists = [TracksideCatalogCredit(name: first.artist, ref: "demo:artist:\(first.artist)")]
        return album
    }

    private static func artist(_ name: String) -> TracksideCatalogArtist {
        TracksideCatalogArtist(ref: "demo:artist:\(name)", serviceID: spotifyID, name: name, identity: StatsCalculator.folded(name))
    }

    private static func playlist(_ index: Int) -> TracksideCatalogPlaylist {
        let playlist = playlistSongs[index]
        return TracksideCatalogPlaylist(ref: "demo:playlist:\(index)", serviceID: spotifyID, name: playlist.name, owner: playlist.owner, trackCount: playlist.songs.count)
    }

    /// Read as the server sends one: a station has no initializer of its own.
    private static func radio(_ index: Int) -> TracksideCatalogRadio? {
        guard stations.indices.contains(index) else { return nil }
        let json = #"{"ref": "demo:radio:\#(index)", "service_id": "\#(spotifyID)", "name": "\#(stations[index])"}"#
        return try? TracksideJSON.decoder.decode(TracksideCatalogRadio.self, from: Data(json.utf8))
    }

    /// A library entry as the server lists it, with its kind.
    private static func json(_ pick: TracksideCatalogPick) -> [String: Any] {
        switch pick {
        case .track(let track):
            ["kind": "track", "ref": track.ref, "service_id": track.serviceID, "title": track.title, "artist": track.artistLine, "album": track.album ?? "", "album_ref": track.albumRef ?? "", "duration_ms": track.durationMS ?? 0]
        case .album(let album):
            ["kind": "album", "ref": album.ref, "service_id": album.serviceID, "name": album.name, "artist": album.artist ?? "", "year": album.year ?? 0, "track_count": album.trackCount ?? 0]
        case .artist(let artist):
            ["kind": "artist", "ref": artist.ref, "service_id": artist.serviceID, "name": artist.name]
        case .playlist(let playlist):
            ["kind": "playlist", "ref": playlist.ref, "service_id": playlist.serviceID, "name": playlist.name, "owner": playlist.owner ?? "", "track_count": playlist.trackCount ?? 0]
        case .radio(let radio):
            ["kind": "radio", "ref": radio.ref, "service_id": radio.serviceID, "name": radio.name]
        }
    }

    private static func some(_ picks: [TracksideCatalogPick?]) -> [TracksideCatalogPick] {
        picks.compactMap(\.self)
    }

    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }
}
#endif
