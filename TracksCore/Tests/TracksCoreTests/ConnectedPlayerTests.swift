import Foundation
import Testing
@testable import TracksCore

@Suite("A progress bar redraws only when it visibly moves")
struct ProgressCadenceTests {
    @Test("a long song on a thin bar waits for its fill to move a whole pixel")
    func longSong() throws {
        // 4 minutes over 300 points at 3x: 900 pixels, one every 0.27 s.
        let interval = try #require(ProgressCadence.interval(duration: 240, length: 300, scale: 3, showsTimes: false))
        #expect(abs(interval - 240.0 / 900) < 0.000_1)
        // The same bar on a 1x screen has a third of the pixels to move through.
        let coarse = try #require(ProgressCadence.interval(duration: 240, length: 300, scale: 1, showsTimes: false))
        #expect(abs(coarse - 0.8) < 0.000_1)
    }

    @Test("times beside the bar still change every second, however slow the bar")
    func timesCapTheWait() {
        // An hour-long mix over 200 points at 2x moves a pixel every 9 seconds.
        #expect(ProgressCadence.interval(duration: 3_600, length: 200, scale: 2, showsTimes: true) == 1)
        #expect(ProgressCadence.interval(duration: 3_600, length: 200, scale: 2, showsTimes: false) == 9)
    }

    @Test("a bar moving faster than the screen refreshes gets every frame")
    func everyFrame() {
        // 10 seconds over 1,500 points at 3x: 450 pixels a second, past 120 Hz.
        #expect(ProgressCadence.interval(duration: 10, length: 1_500, scale: 3, showsTimes: true) == nil)
        // 60 pixels a second is slower than the screen: a redraw every other frame at 120 Hz.
        #expect(ProgressCadence.interval(duration: 30, length: 900, scale: 2, showsTimes: true) == 30.0 / 1_800)
    }

    @Test(
        "an unknown length, or a bar not laid out yet, ticks no faster than its times",
        arguments: [
            (TimeInterval.nan, CGFloat(300)),
            (.infinity, 300),
            (0, 300),
            (-5, 300),
            (240, 0),
            (240, .nan),
        ]
    )
    func unknowns(duration: TimeInterval, length: CGFloat) {
        #expect(ProgressCadence.interval(duration: duration, length: length, scale: 3, showsTimes: true) == 1)
        #expect(ProgressCadence.interval(duration: duration, length: length, scale: 3, showsTimes: false) == nil)
    }
}

@Suite("The main player shows the music where it is")
struct MainPlayerChoiceTests {
    private func choose(speaker: Bool = false, controls: Bool = true, here: Bool = true, song: Bool = true, remembers: Bool = true, queue: Bool = true) -> MainPlayerChoice {
        MainPlayerChoice.choose(hasSpeaker: speaker, controlsDevice: controls, deviceIsHere: here, deviceHasSong: song, remembersDevice: remembers, hasLocalQueue: queue)
    }

    @Test("a speaker with a song wins over another device and this one")
    func speakerFirst() {
        #expect(choose(speaker: true) == .speaker)
    }

    @Test("another device being controlled shows over this device's own queue")
    func remoteOverLocal() {
        #expect(choose(remembers: false) == .remote)
    }

    @Test("a device that drops with the player open stays on show, still, even with a queue here")
    func dropMidSession() {
        #expect(choose(here: false, song: false, queue: true) == .remoteGone)
        #expect(choose(here: false, song: false, queue: false) == .remoteGone)
        #expect(!choose(here: false, song: false, queue: false).closesPlayer)
    }

    @Test("a device that's still here but stopped playing isn't lost: the player moves on to this one, or closes")
    func stoppedIsNotGone() {
        #expect(choose(here: true, song: false, queue: true) == .local)
        #expect(choose(here: true, song: false, queue: false) == .none)
        #expect(choose(here: true, song: false, queue: false).closesPlayer)
    }

    @Test("a device gone before the player ever showed it falls back to this device, or closes")
    func goneBeforeShown() {
        #expect(choose(here: false, song: false, remembers: false, queue: true) == .local)
        #expect(choose(here: false, song: false, remembers: false, queue: false) == .none)
    }

    @Test("control handed back to this device forgets the one that was gone")
    func controlEnded() {
        #expect(choose(controls: false, here: false, song: false) == .local)
    }
}

@Suite("Bringing another device's song here")
struct RemoteMoveTests {
    @Test("the song arriving here hands the player to this device")
    func arrived() {
        #expect(RemoteMove.controlled(afterMoving: "mac", succeeded: true, controlled: "mac") == nil)
    }

    @Test("a song that can't be found here leaves the device in control, with the player on it")
    func notFound() {
        #expect(RemoteMove.controlled(afterMoving: "mac", succeeded: false, controlled: "mac") == "mac")
    }

    @Test("another device chosen meanwhile stays chosen, whether the move worked or not")
    func choiceMeanwhile() {
        #expect(RemoteMove.controlled(afterMoving: "mac", succeeded: true, controlled: "ipad") == "ipad")
        #expect(RemoteMove.controlled(afterMoving: "mac", succeeded: false, controlled: "ipad") == "ipad")
        #expect(RemoteMove.controlled(afterMoving: "mac", succeeded: false, controlled: nil) == nil)
    }
}

@Suite("Up Next somewhere else keeps step with skips")
struct ConnectedQueueTests {
    private let queue = ["a", "b", "c", "d"]

    @Test("skipping to a song in the list drops it and everything before it, at once")
    func skipForward() {
        #expect(ConnectedQueue.remaining(queue, after: "a", id: { $0 }) == ["b", "c", "d"])
        #expect(ConnectedQueue.remaining(queue, after: "c", id: { $0 }) == ["d"])
        #expect(ConnectedQueue.remaining(queue, after: "d", id: { $0 }) == [])
    }

    @Test("a song that isn't in the list, as after Previous or on another speaker, needs reading again")
    func unknown() {
        #expect(ConnectedQueue.remaining(queue, after: "z", id: { $0 }) == nil)
        #expect(ConnectedQueue.remaining(queue, after: nil, id: { $0 }) == nil)
        #expect(ConnectedQueue.remaining([String](), after: "a", id: { $0 }) == nil)
    }
}
