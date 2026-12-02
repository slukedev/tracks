import Testing
import Foundation
@testable import TracksCore

@Suite("What a search covers under the source filter")
struct ServiceSearchScopeTests {
    private static let everything: [SourceID] = [.appleMusic, .device, .server("home"), .server("cabin")]

    // MARK: - Left out

    @Test("one source leaves the others out", arguments: [
        (SourceSelection.only(.appleMusic), ServiceSearchScope(appleMusic: true, library: .off, services: .off)),
        (.only(.device), ServiceSearchScope(appleMusic: false, library: .only(.device), services: .off)),
        (.only(.server("home")), ServiceSearchScope(appleMusic: false, library: .only(.server("home")), services: .server("home"))),
        (.only(.unknown("later")), ServiceSearchScope(appleMusic: false, library: .off, services: .off)),
    ])
    func oneSource(selection: SourceSelection, expected: ServiceSearchScope) {
        #expect(ServiceSearchScope(selection, sources: Self.everything) == expected)
    }

    @Test("every source covers only the ones added")
    func everySource() {
        #expect(ServiceSearchScope(.all, sources: Self.everything) == ServiceSearchScope(appleMusic: true, library: .all, services: .all))
        #expect(ServiceSearchScope(.all, sources: [.appleMusic]) == ServiceSearchScope(appleMusic: true, library: .off, services: .all))
        #expect(ServiceSearchScope(.all, sources: [.server("home")]) == ServiceSearchScope(appleMusic: false, library: .all, services: .all))
    }

    @Test("a library song from outside the chosen source is left out")
    func librarySongs() {
        let file = LocalTrack(origin: .file(path: "a.m4a"), title: "Halo", artist: "Beyoncé")
        let home = LocalTrack(origin: .server(serverID: "home", songID: "1"), title: "Halo", artist: "Beyoncé")
        let cabin = LocalTrack(origin: .server(serverID: "cabin", songID: "2"), title: "Halo", artist: "Beyoncé")

        let device = ServiceSearchScope(.only(.device), sources: Self.everything)
        #expect(device.includes(file))
        #expect(!device.includes(home))

        let server = ServiceSearchScope(.only(.server("home")), sources: Self.everything)
        #expect(server.includes(home))
        #expect(!server.includes(cabin))
        #expect(!server.includes(file))

        #expect(!ServiceSearchScope(.only(.appleMusic), sources: Self.everything).includes(file))
        #expect(ServiceSearchScope(.all, sources: Self.everything).includes(cabin))
    }

    @Test("services are asked only on the chosen server, and only where this device can play them")
    func servicesAsked() {
        let spotifyHome = CatalogServiceAddress(serverID: "home", serviceID: "spotify")
        let tidalHome = CatalogServiceAddress(serverID: "home", serviceID: "tidal")
        let spotifyCabin = CatalogServiceAddress(serverID: "cabin", serviceID: "spotify")
        let searchable = [spotifyHome, tidalHome, spotifyCabin]
        let playsHere: (String) -> Bool = { $0 == "home" }

        #expect(ServiceSearchScope(.only(.appleMusic), sources: Self.everything).services(from: searchable, canPlayHere: { _ in true }).isEmpty)
        #expect(ServiceSearchScope(.only(.server("cabin")), sources: Self.everything).services(from: searchable, canPlayHere: playsHere).isEmpty)
        #expect(ServiceSearchScope(.only(.server("cabin")), sources: Self.everything).services(from: searchable, canPlayHere: { _ in true }) == [spotifyCabin])
        #expect(ServiceSearchScope(.all, sources: Self.everything).services(from: searchable, canPlayHere: playsHere) == [spotifyHome, tidalHome])
    }

    // MARK: - Songs from the services

    @Test("a song listed above, or by a server before, isn't listed again")
    func foldsAcrossServers() {
        let halo = TracksideCatalogTrack(ref: "s.halo", serviceID: "spotify", title: "Halo", artist: "Beyoncé", songKey: "halo")
        let haloAgain = TracksideCatalogTrack(ref: "t.halo", serviceID: "tidal", title: "Halo", artist: "Beyoncé", songKey: "halo")
        let listed = TracksideCatalogTrack(ref: "s.listed", serviceID: "spotify", title: "Listed", songKey: "listed")
        let owned = TracksideCatalogTrack(ref: "s.owned", serviceID: "spotify", title: "Owned", songID: "song-9", songKey: "owned")
        let gone = TracksideCatalogTrack(ref: "s.gone", serviceID: "spotify", title: "Gone", playable: false)
        let answer = CatalogSearchAnswer(query: "halo", found: [
            "cabin": TracksideCatalogSearch(tracks: [haloAgain]),
            "home": TracksideCatalogSearch(tracks: [listed, halo, owned, gone]),
            "removed": TracksideCatalogSearch(tracks: [TracksideCatalogTrack(ref: "x", serviceID: "x", title: "X")]),
        ])

        let songs = ServiceSearchScope.songs(answer, order: ["home", "cabin"], listedKeys: ["listed"]) { serverID, songID in
            serverID == "home" && songID == "song-9" ? "mine" : nil
        }

        #expect(songs.map(\.track.ref) == ["s.halo", "s.owned"])
        #expect(songs.map(\.serverID) == ["home", "home"])
        #expect(songs.map(\.owned) == [nil, "mine"])
    }

    // MARK: - Room in the car's list

    @Test("rows are allotted in order", arguments: [
        // Everything fits.
        ([8, 4, 6], 100, Int.max, [8, 4, 6]),
        // Two each first, then the rest in order.
        ([8, 4, 6, 8], 12, Int.max, [6, 2, 2, 2]),
        // Less room than two each: the first kinds first.
        ([8, 4, 6], 3, Int.max, [2, 1, 0]),
        // Nothing found takes no room, and isn't a section.
        ([0, 4, 0, 6], 6, 1, [0, 4, 0, 0]),
        // Past the car's sections, nothing.
        ([1, 1, 1], 100, 2, [1, 1, 0]),
        // No room at all.
        ([5], 0, Int.max, [0]),
    ])
    func allots(wanted: [Int], room: Int, sections: Int, expected: [Int]) {
        #expect(ServiceSearchScope.allot(wanted, room: room, sections: sections) == expected)
    }
}
