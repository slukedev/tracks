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
    @Test("a speaker with a song wins over another device and this one")
    func speakerFirst() {
        let choice = MainPlayerChoice.choose(hasSpeaker: true, controlsDevice: true, deviceHasSong: true, remembersDevice: true, hasLocalQueue: true)
        #expect(choice == .speaker)
    }

    @Test("another device being controlled shows over this device's own queue")
    func remoteOverLocal() {
        let choice = MainPlayerChoice.choose(hasSpeaker: false, controlsDevice: true, deviceHasSong: true, remembersDevice: false, hasLocalQueue: true)
        #expect(choice == .remote)
    }

    @Test("a device that drops with the player open stays on show, still, even with a queue here")
    func dropMidSession() {
        let withQueue = MainPlayerChoice.choose(hasSpeaker: false, controlsDevice: true, deviceHasSong: false, remembersDevice: true, hasLocalQueue: true)
        let withoutQueue = MainPlayerChoice.choose(hasSpeaker: false, controlsDevice: true, deviceHasSong: false, remembersDevice: true, hasLocalQueue: false)
        #expect(withQueue == .remoteGone)
        #expect(withoutQueue == .remoteGone)
        #expect(!withoutQueue.closesPlayer)
    }

    @Test("a device gone before the player ever showed it falls back to this device, or closes")
    func goneBeforeShown() {
        let withQueue = MainPlayerChoice.choose(hasSpeaker: false, controlsDevice: true, deviceHasSong: false, remembersDevice: false, hasLocalQueue: true)
        let withoutQueue = MainPlayerChoice.choose(hasSpeaker: false, controlsDevice: true, deviceHasSong: false, remembersDevice: false, hasLocalQueue: false)
        #expect(withQueue == .local)
        #expect(withoutQueue == .none)
        #expect(withoutQueue.closesPlayer)
    }

    @Test("control handed back to this device forgets the one that was gone")
    func controlEnded() {
        let choice = MainPlayerChoice.choose(hasSpeaker: false, controlsDevice: false, deviceHasSong: false, remembersDevice: true, hasLocalQueue: true)
        #expect(choice == .local)
    }
}
