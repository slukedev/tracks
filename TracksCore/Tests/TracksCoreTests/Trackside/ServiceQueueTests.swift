import Testing
import Foundation
@testable import TracksCore

@Suite("Starting a queue from the music services")
struct ServiceQueueTests {
    private let spotify = ServiceStreamer(serverID: "home", serviceID: "sp", kind: "spotify")
    private let spotifyCabin = ServiceStreamer(serverID: "cabin", serviceID: "sp2", kind: "spotify")
    private let tidal = ServiceStreamer(serverID: "home", serviceID: "td", kind: "tidal")
    private let home = PlayFromPlace.source(.server("home"))

    private func track(_ title: String, _ artist: String = "Beyoncé", service: String = "sp") -> TracksideCatalogTrack {
        var track = TracksideCatalogTrack(ref: "mc1.\(service).\(title)", serviceID: service, title: title, artist: artist)
        track.playable = true
        return track
    }

    // MARK: - Which server

    @Test("the chosen speaker's server is asked first where more than one server has the service")
    func speakersServerFirst() {
        let order = PlayFromOrder([.service("spotify"), home, .service("tidal")])
        let streamers = [spotify, spotifyCabin, tidal]
        #expect(ServiceFirst.streamers(order: order, playable: [home], streamers: streamers) == [spotify, spotifyCabin])
        #expect(ServiceFirst.streamers(order: order, playable: [home], streamers: streamers, preferring: "cabin") == [spotifyCabin, spotify])
        // Play From's order still comes first: a server is only preferred within a service.
        #expect(ServiceFirst.streamers(order: order, playable: [], streamers: streamers, preferring: "cabin") == [spotifyCabin, spotify, tidal])
    }

    // MARK: - The song asked for

    /// A service that answers after `delay`, with the song or without it.
    private func answering(_ answers: [ServiceStreamer: (delay: Duration, track: TracksideCatalogTrack?)]) -> @Sendable (ServiceStreamer) async -> TracksideCatalogTrack? {
        { streamer in
            guard let answer = answers[streamer] else { return nil }
            try? await Task.sleep(for: answer.delay)
            return Task.isCancelled ? nil : answer.track
        }
    }

    @Test("a service lower in Play From that answers first waits for the ones above it")
    func orderHolds() async {
        let lead = await ServiceLead.find([spotify, tidal], within: .seconds(60), find: answering([
            spotify: (.milliseconds(200), track("Halo")),
            tidal: (.zero, track("Halo", service: "td")),
        ]))
        #expect(lead?.streamer == spotify)

        let passedOver = await ServiceLead.find([spotify, tidal], within: .seconds(60), find: answering([
            spotify: (.milliseconds(100), nil),
            tidal: (.zero, track("Halo", service: "td")),
        ]))
        #expect(passedOver?.streamer == tidal)
    }

    /// Services that never answer, counting who was asked and who was let go.
    private actor Silent {
        private(set) var asked: [ServiceStreamer] = []
        private(set) var cancelled = 0

        func ask(_ streamer: ServiceStreamer) async -> TracksideCatalogTrack? {
            asked.append(streamer)
            // Kept open until the wait is cancelled: nothing ever comes.
            let (never, open) = AsyncStream<Void>.makeStream()
            for await _ in never {}
            open.finish()
            cancelled += 1
            return nil
        }
    }

    @Test("every service is asked at once, so two that never answer wait one limit, not two")
    func oneLimit() async {
        let silent = Silent()
        let none = await ServiceLead.find([spotify, tidal], within: .milliseconds(300)) { await silent.ask($0) }
        #expect(none == nil)
        // Both were asked before the limit, and both were let go at it: one wait in all.
        #expect(Set(await silent.asked) == [spotify, tidal])
        #expect(await silent.cancelled == 2)

        // At the limit, the best found so far plays, though one above it never answered.
        let found = await ServiceLead.find([spotify, tidal], within: .milliseconds(300), find: answering([
            spotify: (.seconds(30), track("Halo")),
            tidal: (.zero, track("Halo", service: "td")),
        ]))
        #expect(found?.streamer == tidal)
    }

    // MARK: - The rest of the queue

    @Test("a queue starts with the songs known now, and those after the first that isn't are looked up while it plays")
    func split() {
        // 0 known, 1 unknown, 2 lead, 3 known, 4 unplayable, 5 known, 6 unknown, 7 known.
        let known: [Int: String?] = [0: "a", 3: "d", 4: String?.none, 5: "f", 7: "h"]
        let split = ServiceQueueSplit.split(count: 8, start: 2, lead: "C") { known[$0] }
        #expect(split.entries == ["a", "C", "d", "f"])
        #expect(split.start == 1)
        // Song 7 is known, but joins after 6 so the order holds.
        #expect(split.pending == 6..<8)

        let allKnown = ServiceQueueSplit.split(count: 3, start: 0, lead: "A") { _ in .some("x") }
        #expect(allKnown.entries == ["A", "x", "x"])
        #expect(allKnown.pending.isEmpty)
    }

    @Test("the rest are each found on their first service that has them, none dropped for want of time")
    func firstMatches() async {
        let matches = ServiceMatches { query, streamer in
            // Every search is slow, and more than four of them run.
            try await Task.sleep(for: .milliseconds(50))
            if streamer.kind == "tidal" { return [TracksideCatalogTrack(ref: "td.\(query)", serviceID: "td", title: String(query.split(separator: " ")[0]), artist: "Beyoncé", playable: true)] }
            return query.hasPrefix("Halo") ? [TracksideCatalogTrack(ref: "sp.halo", serviceID: "sp", title: "Halo", artist: "Beyoncé", playable: true)] : []
        }
        let songs = ["Halo", "Formation", "Alien", "Cuff", "Daddy", "Energy"].map { (title: $0, artist: "Beyoncé", streamers: [spotify, tidal]) }
        let found = await matches.firstMatches(songs)
        #expect(found.count == 6)
        #expect(found[0]?.serviceID == "sp")
        #expect(found[1]?.serviceID == "td")

        let identity = SongIdentity.key(title: "Formation", artistName: "Beyoncé")
        #expect(await matches.knownFirst([spotify, tidal], identity: identity)??.serviceID == "td")
        #expect(await matches.knownFirst([spotify, tidal], identity: SongIdentity.key(title: "Unheard", artistName: "Nobody")) == nil)
    }

    // MARK: - Get

    @Test("Get stays for a song no service is known to have, and goes once one is found")
    func knownForGet() async throws {
        let folder = URL.temporaryDirectory.appending(path: "matches-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "matches.json")
        let halo = SongIdentity.key(title: "Halo", artistName: "Beyoncé")
        let matches = ServiceMatches(file: file) { query, _ in
            query.hasPrefix("Halo") ? [TracksideCatalogTrack(ref: "sp.halo", serviceID: "sp", title: "Halo", artist: "Beyoncé", playable: true)] : []
        }
        #expect(!matches.hasFound(halo, on: [spotify]))
        _ = await matches.find(spotify, title: "Halo", artist: "Beyoncé")
        _ = await matches.find(spotify, title: "Rare B-Side", artist: "Nobody")
        #expect(matches.hasFound(halo, on: [spotify]))
        #expect(!matches.hasFound(halo, on: [tidal]))
        #expect(!matches.hasFound(SongIdentity.key(title: "Rare B-Side", artistName: "Nobody"), on: [spotify]))
        await matches.flush()

        let relaunched = ServiceMatches(file: file) { _, _ in [] }
        await relaunched.prepare()
        #expect(relaunched.hasFound(halo, on: [spotify]))
    }

    // MARK: - Request order

    @MainActor
    @Test("a tap after one still looking up wins, and Pause during a lookup keeps it from starting")
    func turns() async {
        let turns = PlayTurns()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let first = turns.take()
        let slow = Task { await turns.prepare(first) { for await _ in gate { break }; return "service" } }
        for _ in 0..<20 { await Task.yield() }
        #expect(turns.preparing == first)

        // The second plays your own copy at once.
        let second = turns.take()
        #expect(turns.isLatest(second))
        #expect(turns.preparing == nil)
        open.yield()
        #expect(await slow.value == nil)

        let third = turns.take()
        let (gate2, open2) = AsyncStream<Void>.makeStream()
        let looking = Task { await turns.prepare(third) { for await _ in gate2 { break }; return "service" } }
        for _ in 0..<20 { await Task.yield() }
        #expect(turns.stop())
        open2.yield()
        #expect(await looking.value == nil)
        #expect(!turns.isLatest(third))
        // Nothing getting ready: Pause leaves the turns alone.
        let latest = turns.latest
        #expect(!turns.stop())
        #expect(turns.latest == latest)
    }

    // MARK: - The chosen speaker

    @Test("music goes to the chosen speaker only when it's started in Tracks, never from the car")
    func follows() {
        #expect(SpeakerChoice.follows(appIsInFront: true, carIsConnected: false))
        // Tracks open on the phone in the car: the car's pick plays in the car.
        #expect(!SpeakerChoice.follows(appIsInFront: true, carIsConnected: true))
        // Media keys, AirPods or the Lock Screen with Tracks away, on iPhone and Mac alike.
        #expect(!SpeakerChoice.follows(appIsInFront: false, carIsConnected: false))
        #expect(!SpeakerChoice.follows(appIsInFront: false, carIsConnected: true))
    }
}
