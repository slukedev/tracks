import Testing
import Foundation
@testable import TracksCore

@Suite("The chosen speaker: kept for every play until it's let go")
struct SpeakerChoiceTests {
    typealias S = SpeakerSamples
    let kitchen = SpeakerAddress(serverID: "s1", speakerID: "o1")
    let chosenAt = SpeakerSamples.start
    private let scratch = ScratchDefaults()

    func minutes(_ minutes: Double) -> Date { chosenAt.addingTimeInterval(minutes * 60) }

    func sighting(_ board: SpeakerBoard?, serverIsKnown: Bool = true) -> SpeakerChoice.Sighting {
        SpeakerChoice.sighting(of: kitchen, on: board, serverIsKnown: serverIsKnown)
    }

    // MARK: - Let go

    @Test("a speaker gone from its server's list is let go")
    func goneFromTheList() {
        let board = S.board(S.speaker("o2", name: "Living Room"))
        #expect(sighting(board) == .gone)
        #expect(SpeakerChoice(kitchen, at: chosenAt).seen(.gone, at: minutes(1)) == nil)
    }

    @Test("a speaker on a server that's been removed is let go")
    func serverRemoved() {
        #expect(sighting(nil, serverIsKnown: false) == .gone)
    }

    @Test("with nothing played for 30 minutes it's let go, and not a moment before")
    func idleRelease() throws {
        let choice = SpeakerChoice(kitchen, at: chosenAt)
        #expect(choice.releaseDate == minutes(30))
        let kept = try #require(choice.seen(.quiet, at: minutes(29.9)))
        #expect(kept.playedAt == chosenAt)
        #expect(choice.seen(.quiet, at: minutes(30)) == nil)
    }

    @Test("out of reach doesn't stop the idle clock")
    func idleWhileOutOfReach() {
        let choice = SpeakerChoice(kitchen, at: chosenAt)
        #expect(choice.seen(.unknown, at: minutes(10)) != nil)
        #expect(choice.seen(.unknown, at: minutes(31)) == nil)
    }

    @Test("the clock starts when it's seen stopped, however long it played")
    func clockStartsWhenItStops() throws {
        let playing = try #require(SpeakerChoice(kitchen, at: chosenAt).seen(.playing, at: minutes(5)))
        #expect(playing.releaseDate == nil)
        let stillPlaying = try #require(playing.seen(.playing, at: minutes(180)))
        let stopped = try #require(stillPlaying.seen(.quiet, at: minutes(200)))
        #expect(stopped.playedAt == minutes(200))
        #expect(stopped.seen(.quiet, at: minutes(229)) != nil)
        #expect(stopped.seen(.quiet, at: minutes(230)) == nil)
    }

    @Test("the server going out of reach while it played counts as it stopping then")
    func outOfReachWhilePlaying() throws {
        let playing = try #require(SpeakerChoice(kitchen, at: chosenAt).seen(.playing, at: minutes(5)))
        let lost = try #require(playing.seen(.unknown, at: minutes(60)))
        #expect(lost.playedAt == minutes(60))
        #expect(lost.releaseDate == minutes(90))
    }

    // MARK: - What the server says

    @Test("nothing to go on while the server is out of reach, can't reach its speakers, or hasn't said yet")
    func unknownSightings() {
        var unreachable = S.board(S.speaker())
        unreachable.isServerReachable = false
        #expect(sighting(unreachable) == .unknown)

        var unavailable = S.board(S.speaker())
        unavailable.setState(TracksideSpeakersState(state: .unavailable))
        #expect(sighting(unavailable) == .unknown)

        // Back, with the list not read again yet: every speaker is missing, not gone.
        unavailable.setState(TracksideSpeakersState(state: .ok))
        #expect(sighting(unavailable) == .unknown)

        #expect(sighting(SpeakerBoard()) == .unknown)
        #expect(sighting(nil) == .unknown)
    }

    @Test("an offline speaker is still listed: kept, with the idle clock running")
    func offlineIsQuiet() {
        let board = S.board(S.speaker(state: .playing, availability: .unavailable))
        #expect(sighting(board) == .quiet)
    }

    @Test("playing, buffering, or a queue on its way there counts as playing")
    func playingSightings() {
        #expect(sighting(S.board(S.speaker(state: .playing))) == .playing)
        #expect(sighting(S.board(S.speaker(state: .buffering))) == .playing)
        #expect(sighting(S.board(S.speaker(state: .paused))) == .quiet)

        var connecting = S.board(S.speaker(state: .idle))
        let expected = connecting.speaker("o1")!.expecting(playing: nil, from: 0, at: S.start)
        connecting.expect(.transport, on: "o1", expected: expected, purpose: .cast, token: UUID(), deadline: minutes(1))
        #expect(sighting(connecting) == .playing)
    }

    // MARK: - Across a restart

    @Test("a stale choice is dropped at launch, and forgotten")
    func staleAtLaunch() {
        let key = "chosenSpeaker"
        SpeakerChoice(kitchen, at: chosenAt).save(to: scratch.defaults, forKey: key)
        #expect(SpeakerChoice.load(from: scratch.defaults, forKey: key, at: minutes(31)) == nil)
        #expect(scratch.defaults.data(forKey: key) == nil)
    }

    @Test("a recent choice comes back at launch with its idle clock")
    func recentAtLaunch() throws {
        let key = "chosenSpeaker"
        SpeakerChoice(kitchen, at: chosenAt).save(to: scratch.defaults, forKey: key)
        let loaded = try #require(SpeakerChoice.load(from: scratch.defaults, forKey: key, at: minutes(20)))
        #expect(loaded.address == kitchen)
        #expect(loaded.releaseDate == minutes(30))
    }

    @Test("one playing when the app closed counts as stopping when it was last seen")
    func playingAtClose() throws {
        let key = "chosenSpeaker"
        let playing = try #require(SpeakerChoice(kitchen, at: chosenAt).seen(.playing, at: minutes(50)))
        playing.save(to: scratch.defaults, forKey: key)
        let loaded = try #require(SpeakerChoice.load(from: scratch.defaults, forKey: key, at: minutes(60)))
        #expect(loaded.releaseDate == minutes(80))
        #expect(SpeakerChoice.load(from: scratch.defaults, forKey: key, at: minutes(81)) == nil)
    }

    @Test("choosing this device forgets it")
    func clearing() {
        let key = "chosenSpeaker"
        SpeakerChoice(kitchen, at: chosenAt).save(to: scratch.defaults, forKey: key)
        SpeakerChoice.forget(in: scratch.defaults, forKey: key)
        #expect(SpeakerChoice.load(from: scratch.defaults, forKey: key, at: chosenAt) == nil)
    }

    // MARK: - A new queue for it

    @Test("a queue with nothing the server can play can't go there")
    func nothingPlayable() {
        #expect(SpeakerChoice.queue([nil, nil], startingAt: 0, shuffled: false, repeatMode: .off, context: nil) == nil)
        #expect(SpeakerChoice.queue([], startingAt: 0, shuffled: false, repeatMode: .off, context: nil) == nil)
    }

    @Test("songs it can't play are left out, and it starts at the one asked for or the next it can play")
    func leavesOutWhatItCantPlay() throws {
        let items: [TracksideSpeakerPlayRequest.Item?] = [.song("a"), nil, .ref("mc1.t1"), .song("c")]
        let fromRef = try #require(SpeakerChoice.queue(items, startingAt: 2, shuffled: false, repeatMode: .all, context: nil))
        #expect(fromRef.request.items == [.song("a"), .ref("mc1.t1"), .song("c")])
        #expect(fromRef.request.startIndex == 1)
        #expect(fromRef.request.repeatMode == .all)
        #expect(fromRef.first == 2)

        let fromMissing = try #require(SpeakerChoice.queue(items, startingAt: 1, shuffled: false, repeatMode: .off, context: nil))
        #expect(fromMissing.request.startIndex == 1)
        #expect(fromMissing.first == 2)

        let pastTheEnd = try #require(SpeakerChoice.queue([.song("a"), nil], startingAt: 1, shuffled: true, repeatMode: .off, context: nil))
        #expect(pastTheEnd.request.startIndex == 0)
        #expect(pastTheEnd.request.shuffle == true)
        #expect(pastTheEnd.first == 0)
    }

    @Test("a long queue keeps the most the server takes, around the song asked for")
    func longQueue() throws {
        let limit = TracksideSpeakerPlayRequest.itemLimit
        let items: [TracksideSpeakerPlayRequest.Item?] = (0..<(limit + 500)).map { .song("\($0)") }
        let built = try #require(SpeakerChoice.queue(items, startingAt: limit + 400, shuffled: false, repeatMode: .off, context: nil))
        #expect(built.request.items.count == limit)
        #expect(built.request.items[built.request.startIndex ?? -1] == .song("\(limit + 400)"))
        #expect(built.first == limit + 400)
    }
}
