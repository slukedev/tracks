import Testing
import Foundation
@testable import TracksCore

@MainActor
@Suite("Opening the relay one start at a time")
struct RelayOpenerTests {
    /// A server whose relay starts wait until the test lets them answer.
    private actor Server {
        private(set) var starts: [TracksideSpeakerPlayRequest?] = []
        private var waiting: [CheckedContinuation<TracksideRelaySession, any Error>] = []

        func start(_ play: TracksideSpeakerPlayRequest?) async throws -> TracksideRelaySession {
            starts.append(play)
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }

        var waitingCount: Int { waiting.count }

        func answer(with result: Result<TracksideRelaySession, any Error>) {
            guard !waiting.isEmpty else { return }
            waiting.removeFirst().resume(with: result)
        }
    }

    private struct Refused: Error {}

    private let playA = TracksideSpeakerPlayRequest(items: [.ref("a")], mode: .replace)
    private let playB = TracksideSpeakerPlayRequest(items: [.ref("b")], mode: .replace)

    private func session(ended: Bool = false) throws -> TracksideRelaySession {
        try TracksideJSON.decoder.decode(TracksideRelaySession.self, from: TracksideFixtures.data(ended ? "relay-session-ended.json" : "relay-session.json"))
    }

    /// Lets the main actor run the second open up to its wait.
    private func settle(_ server: Server, starts: Int) async {
        for _ in 0..<200 where await server.starts.count < starts { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
    }

    @Test("two taps before the server answers start one session, and the second play is sent on it")
    func twoTapsOneSession() async throws {
        let server = Server()
        let opener = RelayOpener()
        let start: @Sendable (TracksideSpeakerPlayRequest?) async throws -> TracksideRelaySession = { try await server.start($0) }
        async let first = opener.open(serverID: "home", play: playA, start: start)
        await settle(server, starts: 1)
        async let second = opener.open(serverID: "home", play: playB, start: start)
        await settle(server, starts: 1)
        await server.answer(with: .success(try session()))

        let (a, b) = try await (first, second)
        #expect(await server.starts == [playA])
        #expect(a.session.id == b.session.id)
        #expect(a.played)
        // Its own play didn't go with the start: the caller sends it.
        #expect(!b.played)
        #expect(!opener.isOpening)
    }

    @Test("the same play asked twice is sent once")
    func samePlayOnce() async throws {
        let server = Server()
        let opener = RelayOpener()
        let start: @Sendable (TracksideSpeakerPlayRequest?) async throws -> TracksideRelaySession = { try await server.start($0) }
        async let first = opener.open(serverID: "home", play: playA, start: start)
        await settle(server, starts: 1)
        async let again = opener.open(serverID: "home", play: playA, start: start)
        await settle(server, starts: 1)
        await server.answer(with: .success(try session()))
        let (a, b) = try await (first, again)
        #expect(a.played && b.played)
        #expect(await server.starts.count == 1)
    }

    @Test("a start that fails fails the same ask, but a different play tries its own")
    func failures() async throws {
        let server = Server()
        let opener = RelayOpener()
        let start: @Sendable (TracksideSpeakerPlayRequest?) async throws -> TracksideRelaySession = { try await server.start($0) }
        let (playA, playB) = (playA, playB)

        let first = Task { try await opener.open(serverID: "home", play: playA, start: start) }
        await settle(server, starts: 1)
        let same = Task { try await opener.open(serverID: "home", play: playA, start: start) }
        await settle(server, starts: 1)
        await server.answer(with: .failure(Refused()))
        await #expect(throws: Refused.self) { try await first.value }
        await #expect(throws: Refused.self) { try await same.value }
        #expect(await server.starts.count == 1)

        // A bare warm-up start that fails leaves a waiting play to start on its own.
        let bare = Task { try await opener.open(serverID: "home", play: nil, start: start) }
        await settle(server, starts: 2)
        let play = Task { try await opener.open(serverID: "home", play: playB, start: start) }
        await settle(server, starts: 2)
        await server.answer(with: .failure(Refused()))
        await settle(server, starts: 3)
        await server.answer(with: .success(try session()))
        await #expect(throws: Refused.self) { try await bare.value }
        #expect(try await play.value.played)
        #expect(await server.starts == [playA, nil, playB])
    }

    @Test("a session that ended as it opened isn't shared, and another server's start never waits")
    func endedAndOtherServer() async throws {
        let server = Server()
        let opener = RelayOpener()
        let start: @Sendable (TracksideSpeakerPlayRequest?) async throws -> TracksideRelaySession = { try await server.start($0) }

        async let first = opener.open(serverID: "home", play: playA, start: start)
        await settle(server, starts: 1)
        async let elsewhere = opener.open(serverID: "cabin", play: playB, start: start)
        await settle(server, starts: 2)
        #expect(await server.waitingCount == 2)
        await server.answer(with: .success(try session(ended: true)))
        await server.answer(with: .success(try session()))
        _ = try await (first, elsewhere)

        async let ended = opener.open(serverID: "home", play: playA, start: start)
        await settle(server, starts: 3)
        async let after = opener.open(serverID: "home", play: playA, start: start)
        await settle(server, starts: 3)
        await server.answer(with: .success(try session(ended: true)))
        await settle(server, starts: 4)
        await server.answer(with: .success(try session()))
        #expect(try await ended.session.hasEnded)
        #expect(try await !after.session.hasEnded)
        #expect(await server.starts.count == 4)
    }

    @Test("music services get about 30 seconds for their first audio, a playing stream far less, and a stall says where it stopped")
    func firstAudio() {
        let before = (0..<20).compactMap { RelayFirstAudio.delay(try: $0, hasPlayedAudio: false) }
        let after = (0..<20).compactMap { RelayFirstAudio.delay(try: $0, hasPlayedAudio: true) }
        let total = before.reduce(Duration.zero, +)
        #expect(total >= .seconds(25) && total <= .seconds(35))
        #expect(after.reduce(Duration.zero, +) < .seconds(6))
        #expect(RelayFirstAudio.stalled(.starting) == "Music Assistant didn't connect to this device. Your server's dashboard says why.")
        #expect(RelayFirstAudio.stalled(.ready) == "Music Assistant didn't send any music. Your server's dashboard says why.")
        #expect(RelayFirstAudio.stalled(.playing) == nil)
    }

    @Test("taps between two servers open one session on each, and a start on one server never stands in for the other's")
    func twoServers() async throws {
        let home = Server()
        let cabin = Server()
        let opener = RelayOpener()
        async let a = opener.open(serverID: "home", play: playA) { try await home.start($0) }
        await settle(home, starts: 1)
        async let b = opener.open(serverID: "cabin", play: playB) { try await cabin.start($0) }
        await settle(cabin, starts: 1)
        // Back to the first server while both are on their way: it waits for its own start.
        async let c = opener.open(serverID: "home", play: playA) { try await home.start($0) }
        await settle(home, starts: 1)
        #expect(opener.isOpening(on: "home") && opener.isOpening(on: "cabin"))
        await cabin.answer(with: .success(try session()))
        await home.answer(with: .success(try session()))
        let (first, second, third) = try await (a, b, c)
        #expect(await home.starts == [playA])
        #expect(await cabin.starts == [playB])
        #expect(first.session.id == third.session.id && third.played)
        #expect(second.played)
        #expect(!opener.isOpening)
    }

    @Test("a session that opens after a newer tap moved to another server is ended; on the same server it's kept")
    func orphans() {
        #expect(RelayOpener.keep(openedOn: "home", current: "home") == .adopt)
        #expect(RelayOpener.keep(openedOn: "home", current: "cabin") == .end)
        #expect(RelayOpener.keep(openedOn: "home", current: nil) == .end)
    }

    @Test("a stream that sits silent is read again well before the wait for first audio runs out")
    func silence() {
        #expect(RelayFirstAudio.silence < RelayFirstAudio.beforeAudioInAll / 4)
        #expect(RelayFirstAudio.beforeAudioInAll >= .seconds(25))
    }
}
