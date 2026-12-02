import Testing
import Foundation
@testable import TracksCore

@Suite("Music services in Play From")
struct ServicePlayFromTests {
    private let spotify = ServiceStreamer(serverID: "home", serviceID: "sp", kind: "spotify")
    private let spotifyCabin = ServiceStreamer(serverID: "cabin", serviceID: "sp2", kind: "spotify")
    private let tidal = ServiceStreamer(serverID: "home", serviceID: "td", kind: "tidal")
    private let home = PlayFromPlace.source(.server("home"))

    @Test("a service keeps its place in the stored order, and an old build's value reads back unchanged")
    func places() {
        #expect(PlayFromPlace(rawValue: "service:spotify") == .service("spotify"))
        #expect(PlayFromPlace.service("spotify").rawValue == "service:spotify")
        #expect(PlayFromPlace(rawValue: "service:") == .source(.unknown("service:")))
        let order = PlayFromOrder(rawValue: "service:spotify\nserver:home\nappleMusic")
        #expect(order.places == [.service("spotify"), home, .source(.appleMusic)])
        #expect(PlayFromOrder(rawValue: order.rawValue) == order)
    }

    @Test("only services ranked above the first copy of yours that plays are asked, every server that has them")
    func whoIsAsked() {
        let streamers = [spotify, spotifyCabin, tidal]
        let servicesFirst = PlayFromOrder([.service("spotify"), home, .service("tidal")])
        #expect(ServiceFirst.streamers(order: servicesFirst, playable: [home], streamers: streamers) == [spotify, spotifyCabin])
        // Your copy first: it plays at once, nobody is asked.
        let yoursFirst = PlayFromOrder([home, .service("spotify")])
        #expect(ServiceFirst.streamers(order: yoursFirst, playable: [home], streamers: streamers).isEmpty)
        // Your copy can't play now: every service in the order is asked, in order.
        #expect(ServiceFirst.streamers(order: servicesFirst, playable: [], streamers: streamers) == [spotify, spotifyCabin, tidal])
        // A service nobody moved goes last, so nothing changes until someone moves it up.
        #expect(ServiceFirst.streamers(order: .standard, playable: [home], streamers: streamers).isEmpty)
        #expect(ServiceFirst.streamers(order: servicesFirst, playable: [home], streamers: []).isEmpty)
    }

    @Test("a song picked on a service starts at that service: others above it don't come first")
    func picked() {
        let order = PlayFromOrder([.service("tidal"), .service("spotify"), home])
        #expect(ServiceFirst.streamers(order: order, playable: [home], streamers: [spotify, tidal], picked: "spotify") == [spotify])
    }

    private final class Services: CatalogService {
        let list: TracksideCatalogServiceList
        init(_ list: TracksideCatalogServiceList) { self.list = list }
        func catalogServices() async throws -> TracksideCatalogServiceList { list }
        func searchCatalog(_ query: String, types: [TracksideClient.CatalogType], services: [String], limit: Int) async throws -> TracksideCatalogSearch { TracksideCatalogSearch() }
        func catalogItem(_ ref: String, cursor: String?, limit: Int?) async throws -> TracksideCatalogItem { throw TracksideError.notFound }
        func catalogLibrary(service id: String, kind: TracksideCatalogLibraryPage.Kind, cursor: String?, limit: Int) async throws -> TracksideCatalogLibraryPage { throw TracksideError.notFound }
    }

    @MainActor
    @Test("Play From lists each kind once, ready where any server has it ready, and says why one isn't")
    func standings() async throws {
        let hidden = try #require(try TracksideJSON.decoder.decode(TracksideCatalogServiceList.self, from: TracksideFixtures.data("catalog-services-not-shared.json")).services.first)
        let shared = TracksideCatalogService(id: "sp9", name: "Spotify", logoKey: "spotify", capabilities: [.search])
        let signedOut = TracksideCatalogService(id: "td1", name: "Tidal", logoKey: "tidal", account: .init(state: .signedOut))
        let catalog = StreamingCatalog()
        catalog.attach(serverID: "home", name: "Home", service: Services(TracksideCatalogServiceList(services: [hidden, signedOut])), features: .init(relay: true))
        catalog.attach(serverID: "cabin", name: "Cabin", service: Services(TracksideCatalogServiceList(services: [shared])), features: .init(relay: false))
        for _ in 0..<100 where catalog.services["home"] == nil || catalog.services["cabin"] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        // Cabin's Spotify can't play here, Home's isn't shared: one Spotify row, not ready.
        #expect(catalog.servicePlaces.map(\.kind) == ["spotify", "tidal"])
        #expect(catalog.servicePlaces.map(\.standing) == [.notShared, .signedOut])
        #expect(catalog.standing(of: shared, on: "cabin") == .unavailable)
        #expect(catalog.streamers.isEmpty)
        #expect(TracksideCatalogService(id: "abc", name: "Odd").placeKind == "abc")
        #expect(ServiceStanding.notShared.help("Spotify") == "Share Spotify with Trackside's user in Music Assistant.")
        #expect(ServiceStanding.ready.word == nil)
    }

    private struct Fake: Sendable {
        let counter = Counter()
        func search(_ answers: [TracksideCatalogTrack], fails: Bool = false) -> ServiceMatches.Search {
            { [counter] _, _ in
                await counter.add()
                if fails { throw URLError(.timedOut) }
                return answers
            }
        }
    }

    private actor Counter {
        private(set) var count = 0
        func add() { count += 1 }
    }

    private func track(_ title: String, _ artist: String, service: String = "sp", playable: Bool = true) -> TracksideCatalogTrack {
        var track = TracksideCatalogTrack(ref: "mc1.\(title)", serviceID: service, title: title, artist: artist)
        track.playable = playable
        return track
    }

    @Test("a match is the same song on that service, kept so it isn't asked again; a miss is kept for less time")
    func matches() async throws {
        let fake = Fake()
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let time = Clock(clock)
        let matches = ServiceMatches(now: { time.now }, search: fake.search([
            track("Halo (Live)", "Beyoncé"),
            track("Halo", "Beyoncé", service: "other"),
            track("halo", "Beyonce", playable: false),
            track("Halo", "Beyoncé"),
        ]))
        let found = await matches.find(spotify, title: "Halo", artist: "Beyonce")
        #expect(found?.title == "Halo" && found?.serviceID == "sp" && found?.isPlayable == true)
        _ = await matches.find(spotify, title: "Halo", artist: "Beyonce")
        #expect(await fake.counter.count == 1)

        let missing = await matches.find(spotify, title: "Nothing Like It", artist: "Nobody")
        #expect(missing == nil)
        #expect(await matches.known(spotify, identity: SongIdentity.key(title: "Nothing Like It", artistName: "Nobody")) == .some(nil))
        clock.addTimeInterval(2 * 24 * 3_600)
        time.set(clock)
        // The miss has gone stale and is asked again; the match is still good.
        #expect(await matches.known(spotify, identity: SongIdentity.key(title: "Nothing Like It", artistName: "Nobody")) == nil)
        #expect(await matches.known(spotify, identity: SongIdentity.key(title: "Halo", artistName: "Beyonce"))??.title == "Halo")
    }

    @Test("a search that fails isn't kept, and what's kept survives a relaunch")
    func failuresAndFile() async throws {
        let failing = Fake()
        let matches = ServiceMatches(search: failing.search([], fails: true))
        #expect(await matches.find(spotify, title: "Halo", artist: "Beyoncé") == nil)
        #expect(await matches.find(spotify, title: "Halo", artist: "Beyoncé") == nil)
        #expect(await failing.counter.count == 2)

        let folder = URL.temporaryDirectory.appending(path: "matches-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "matches.json")
        let first = ServiceMatches(file: file, search: Fake().search([track("Halo", "Beyoncé")]))
        _ = await first.find(spotify, title: "Halo", artist: "Beyoncé")
        await first.flush()
        let again = Fake()
        let relaunched = ServiceMatches(file: file, search: again.search([]))
        #expect(await relaunched.find(spotify, title: "Halo", artist: "Beyoncé")?.ref == "mc1.Halo")
        #expect(await again.counter.count == 0)
    }

    /// A clock a test moves by hand.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date { lock.withLock { value } }
        func set(_ date: Date) { lock.withLock { value = date } }
    }
}
