import Foundation

// The music services' own picks (contract section 2, `GET /catalog/recommendations`): rows of
// songs, albums, artists, playlists and stations, each row a service's, in the order Music
// Assistant gives them. Read as leniently as the rest of the catalog: a pick of a kind this
// build doesn't know, or in a shape it can't read, is left out, never its row.

/// `GET /catalog/recommendations`.
public struct TracksideCatalogRecommendations: Decodable, Sendable, Hashable {
    /// False when a service didn't answer in time; the rows that did are still here.
    public var isComplete: Bool
    /// How each service asked did.
    public var services: [TracksideCatalogSearch.Answer]
    public var shelves: [TracksideCatalogShelf]

    public init(isComplete: Bool = true, services: [TracksideCatalogSearch.Answer] = [], shelves: [TracksideCatalogShelf] = []) {
        self.isComplete = isComplete
        self.services = services
        self.shelves = shelves
    }

    enum CodingKeys: String, CodingKey {
        case services, shelves
        case isComplete = "complete"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isComplete = (try? container.decodeIfPresent(Bool.self, forKey: .isComplete)) ?? true
        services = (try? container.decodeIfPresent([TracksideLenientElement<TracksideCatalogSearch.Answer>].self, forKey: .services))?.compactMap(\.value) ?? []
        shelves = (try? container.decodeIfPresent([TracksideLenientElement<TracksideCatalogShelf>].self, forKey: .shelves))?.compactMap(\.value) ?? []
    }
}

/// One of a service's rows of picks.
public struct TracksideCatalogShelf: Decodable, Sendable, Hashable, Identifiable {
    public enum Layout: String, TracksideOpenEnum {
        /// Recently played, in the order it played.
        case timeline, unknown
    }

    /// The same for as long as Music Assistant keeps the row.
    public var id: String
    public var serviceID: String
    /// The server's words, shown as they are.
    public var title: String
    public var subtitle: String?
    /// Nil for a row of tiles.
    public var layout: Layout?
    /// Each ref once.
    public var items: [TracksideCatalogPick]

    public init(id: String, serviceID: String, title: String, subtitle: String? = nil, layout: Layout? = nil, items: [TracksideCatalogPick]) {
        self.id = id
        self.serviceID = serviceID
        self.title = title
        self.subtitle = subtitle
        self.layout = layout
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, items
        case serviceID = "service_id"
        case layout = "type"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        serviceID = ((try? container.decodeIfPresent(String.self, forKey: .serviceID)) ?? "").lowercased()
        title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
        subtitle = try? container.decodeIfPresent(String.self, forKey: .subtitle)
        layout = try? container.decodeIfPresent(Layout.self, forKey: .layout)
        let read = (try? container.decodeIfPresent([TracksideLenientElement<TracksideCatalogPick>].self, forKey: .items))?.compactMap(\.value) ?? []
        var seen = Set<String>()
        items = read.filter { seen.insert($0.ref).inserted }
    }
}

/// A song, or an album, artist, playlist or station, told apart by its `kind`.
public enum TracksideCatalogPick: Decodable, Sendable, Hashable, Identifiable {
    case track(TracksideCatalogTrack)
    case album(TracksideCatalogAlbum)
    case artist(TracksideCatalogArtist)
    case playlist(TracksideCatalogPlaylist)
    case radio(TracksideCatalogRadio)

    enum CodingKeys: String, CodingKey {
        case kind
    }

    /// Throws for a kind this build doesn't know, so a lenient list leaves it out.
    public init(from decoder: any Decoder) throws {
        let kind = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .kind)
        switch kind {
        case "track": self = .track(try TracksideCatalogTrack(from: decoder))
        case "album": self = .album(try TracksideCatalogAlbum(from: decoder))
        case "artist": self = .artist(try TracksideCatalogArtist(from: decoder))
        case "playlist": self = .playlist(try TracksideCatalogPlaylist(from: decoder))
        case "radio": self = .radio(try TracksideCatalogRadio(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: try decoder.container(keyedBy: CodingKeys.self), debugDescription: "Not a kind of pick this build knows: \(kind)")
        }
    }

    public var id: String { ref }

    public var ref: String {
        switch self {
        case .track(let track): track.ref
        case .album(let album): album.ref
        case .artist(let artist): artist.ref
        case .playlist(let playlist): playlist.ref
        case .radio(let radio): radio.ref
        }
    }

    public var serviceID: String {
        switch self {
        case .track(let track): track.serviceID
        case .album(let album): album.serviceID
        case .artist(let artist): artist.serviceID
        case .playlist(let playlist): playlist.serviceID
        case .radio(let radio): radio.serviceID
        }
    }

    public var name: String {
        switch self {
        case .track(let track): track.title
        case .album(let album): album.name
        case .artist(let artist): artist.name
        case .playlist(let playlist): playlist.name
        case .radio(let radio): radio.name
        }
    }

    public var artworkID: String? {
        switch self {
        case .track(let track): track.artworkID
        case .album(let album): album.artworkID
        case .artist(let artist): artist.artworkID
        case .playlist(let playlist): playlist.artworkID
        case .radio(let radio): radio.artworkID
        }
    }
}
