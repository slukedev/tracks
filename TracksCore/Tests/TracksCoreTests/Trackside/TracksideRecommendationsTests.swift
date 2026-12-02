import Foundation
import Testing
@testable import TracksCore

@Suite("The music services' picks on the wire")
struct TracksideRecommendationsWireTests {
    private func fixture() throws -> TracksideCatalogRecommendations {
        try TracksideJSON.decoder.decode(TracksideCatalogRecommendations.self, from: TracksideFixtures.data("catalog-recommendations.json"))
    }

    @Test("a partial answer keeps the rows that came, each pick read as its kind")
    func partial() throws {
        let answer = try fixture()
        #expect(!answer.isComplete)
        #expect(answer.services.map(\.state) == [.ok, .ok, .timedOut])
        #expect(answer.shelves.map(\.title) == ["Stations for You", "Jump back in"])

        let stations = try #require(answer.shelves.first)
        guard case .radio(let radio) = try #require(stations.items.first) else {
            Issue.record("The station wasn't read as one")
            return
        }
        #expect(radio.name == "Beyoncé & Similar Artists Station")
        #expect(stations.layout == nil)

        let jump = try #require(answer.shelves.last)
        #expect(jump.layout == .timeline)
        #expect(jump.subtitle == "Your recent rotation")
        #expect(jump.serviceID == "bqtyy4kcexcsg6wa0y4w5")
        guard case .track(let track) = jump.items[0], case .album(let album) = jump.items[1],
              case .playlist(let playlist) = jump.items[2], case .artist(let artist) = jump.items[3]
        else {
            Issue.record("The row's picks weren't read as their kinds: \(jump.items)")
            return
        }
        #expect(track.title == "Halo")
        #expect(track.songKey == "halo\u{1F}beyonce")
        #expect(album.trackCount == 11)
        #expect(playlist.owner == "Spotify")
        #expect(artist.identity == "beyonce")
    }

    @Test("a pick of an unknown kind or shape is left out, never its row; a repeated ref shows once")
    func lenient() throws {
        let json = """
        {"complete": true, "shelves": [
          {"id": "a", "service_id": "S1", "title": "Mixed", "type": "carousel", "items": [
            {"kind": "podcast", "ref": "p1", "name": "A Show"},
            {"kind": "track", "ref": "t1", "title": "One"},
            {"kind": "album", "name": "No Ref"},
            {"ref": "t2", "title": "No Kind"},
            {"kind": "track", "ref": "t1", "title": "One Again"}
          ]},
          {"title": "No Id"}
        ]}
        """
        let answer = try TracksideJSON.decoder.decode(TracksideCatalogRecommendations.self, from: Data(json.utf8))
        let shelf = try #require(answer.shelves.first)
        #expect(answer.shelves.count == 1)
        #expect(shelf.serviceID == "s1")
        #expect(shelf.layout == .unknown)
        #expect(shelf.items.map(\.ref) == ["t1"])
        #expect(shelf.items.first?.name == "One")
    }
}

@Suite("The music services' picks from your servers")
@MainActor
struct StreamingRecommendationsTests {
    private final class FakeCatalog: CatalogService {
        let services: TracksideCatalogServiceList
        let picks: Result<TracksideCatalogRecommendations, TracksideError>

        init(services: TracksideCatalogServiceList, picks: Result<TracksideCatalogRecommendations, TracksideError>) {
            self.services = services
            self.picks = picks
        }

        func catalogServices() async throws -> TracksideCatalogServiceList { services }

        func searchCatalog(_ query: String, types: [TracksideClient.CatalogType], services: [String], limit: Int) async throws -> TracksideCatalogSearch {
            TracksideCatalogSearch()
        }

        func catalogItem(_ ref: String, cursor: String?, limit: Int?) async throws -> TracksideCatalogItem {
            throw TracksideError.notFound
        }

        func catalogLibrary(service id: String, kind: TracksideCatalogLibraryPage.Kind, cursor: String?, limit: Int) async throws -> TracksideCatalogLibraryPage {
            throw TracksideError.notFound
        }

        func catalogRecommendations(services: [String], limit: Int) async throws -> TracksideCatalogRecommendations {
            try picks.get()
        }
    }

    /// The fixture's services, Spotify and Tidal signed in, with Apple Music added as the
    /// first fixture row's service.
    private func services() throws -> TracksideCatalogServiceList {
        var list = try TracksideJSON.decoder.decode(TracksideCatalogServiceList.self, from: TracksideFixtures.data("catalog-services.json"))
        list.services.append(TracksideCatalogService(id: "bm1zt0k6dk6mzz0n3vw5d", name: "Apple Music", logoKey: "apple_music", capabilities: [.search]))
        return list
    }

    private func picks() throws -> TracksideCatalogRecommendations {
        try TracksideJSON.decoder.decode(TracksideCatalogRecommendations.self, from: TracksideFixtures.data("catalog-recommendations.json"))
    }

    private func attached(_ servers: [(id: String, name: String, picks: Result<TracksideCatalogRecommendations, TracksideError>)]) async throws -> StreamingCatalog {
        let catalog = StreamingCatalog()
        for server in servers {
            catalog.attach(serverID: server.id, name: server.name, service: FakeCatalog(services: try services(), picks: server.picks), features: TracksideMe.Catalog(relay: true))
        }
        for _ in 0..<3_000 where servers.contains(where: { catalog.services[$0.id] == nil }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return catalog
    }

    @Test("every server's rows come together in server order, without Apple Music's, and a server that fails shows none")
    func merge() async throws {
        let catalog = try await attached([
            (id: "lake", name: "Lake House", picks: .success(try picks())),
            (id: "away", name: "Away", picks: .failure(.unavailable(code: "catalog_unavailable", retryAfter: 10))),
            (id: "home", name: "Home", picks: .success(try picks())),
        ])
        // Asked as each server's services arrive; a load from Play meanwhile waits for that answer.
        await catalog.loadRecommendations()

        let rows = catalog.recommendationShelves()
        #expect(rows.map(\.serverID) == ["home", "lake"])
        #expect(rows.map(\.service.name) == ["Spotify", "Spotify"])
        #expect(rows.map(\.shelf.title) == ["Jump back in", "Jump back in"])
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(catalog.recommendationShelves { $0 == "lake" }.map(\.serverID) == ["lake"])

        catalog.detach(serverID: "home")
        #expect(catalog.recommendationShelves().map(\.serverID) == ["lake"])
    }

    @Test("Play leaves out a service's recently played, rows mostly of Recently Played's albums, and rows past three a service")
    func shown() throws {
        let service = TracksideCatalogService(id: "s", name: "Spotify")
        func album(_ name: String) -> TracksideCatalogPick {
            .album(TracksideCatalogAlbum(ref: "album:\(name)", serviceID: "s", name: name, artist: "Juniper Lane"))
        }
        func row(_ id: String, _ title: String, _ items: [TracksideCatalogPick]) -> RecommendationShelf {
            RecommendationShelf(serverID: "home", service: service, shelf: TracksideCatalogShelf(id: id, serviceID: "s", title: title, items: items))
        }
        let recent: Set<String> = [RecommendationShelf.albumKey(title: "Coastlines", artist: "juniper lane")]
        let rows = [
            row("1", "Recently Played", [album("Golden")]),
            row("2", "Back Again", [album("Coastlines"), album("Golden")]),
            row("3", "For You", [album("Coastlines"), album("Golden"), album("Fieldnotes")]),
            row("4", "New", [album("Hour Satellite")]),
            row("5", "More", [album("Fieldnotes")]),
            row("6", "Even More", [album("Golden")]),
        ]
        let shown = RecommendationShelf.shown(rows, recent: recent)
        #expect(shown.map(\.shelf.id) == ["3", "4", "5"])
        #expect(shown.first?.shelf.items.map(\.name) == ["Golden", "Fieldnotes"])
    }
}
