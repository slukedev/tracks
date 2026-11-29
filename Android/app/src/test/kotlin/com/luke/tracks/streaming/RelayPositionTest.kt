package com.luke.tracks.streaming

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The position the relay player shows, sampled as the session would: four times a second, with
 * the audio's program date while it plays. The phone hears the relay about 2.5 s ahead of Music
 * Assistant's clock (the server publishes audio before its timestamp, and the player starts at
 * the first segment), while the relay's latency says 4 s behind. What plays here is the truth:
 * the server's reports only start the count when nothing here knows where the song is.
 */
class RelayPositionTest {
    private val items = listOf(
        RelayItem("q1", "srv1/a", "A", null, null, null, 200_000, null),
        RelayItem("q2", "srv1/b", "B", null, null, null, 200_000, null),
    )

    /** Music Assistant: 10 s into song A at server time 1_000_000. */
    private val playing = RelayStatus(
        serverId = SERVER,
        wantsToPlay = true,
        items = items,
        positionMs = 10_000,
        positionAtMs = 1_000_000,
        latencyMs = 4_000,
        stream = RelayStream("http://home/h1/1/master.m3u8?mt=t", "/h1/1/master.m3u8"),
    )

    private val ahead = 2_500L

    private class Run(val clock: RelayPosition) {
        val shown = mutableListOf<Long>()
        fun sample(state: RelayStatus, now: Long, audible: Long?, playing: Boolean) {
            shown += clock.position(state, now, audible, playing)
        }
    }

    private fun List<Long>.steps() = zipWithNext { a, b -> b - a }

    private fun placed(mediaId: String, at: Long, seq: Long) = RelayStatus.Placed(mediaId, at, seq)

    @Test fun aStallWhilePlayingHoldsStillInsteadOfJumpingBack() {
        val run = Run(RelayPosition())
        var now = 1_000_000L
        var audible = now + ahead
        repeat(20) {
            run.sample(playing, now, audible, playing = true)
            now += 250; audible += 250
        }
        // The player runs dry for a second: no audio, so no program date.
        repeat(4) {
            run.sample(playing, now, null, playing = false)
            now += 250
        }
        // The audio carries on where it stopped.
        repeat(8) {
            run.sample(playing, now, audible, playing = true)
            now += 250; audible += 250
        }
        val steps = run.shown.steps()
        assertTrue("never goes back: $steps", steps.all { it >= 0 })
        assertTrue("never leaps: $steps", steps.all { it <= 250 })
        assertEquals("starts where the audio is", 12_500L, run.shown.first())
        assertEquals("and ends where the audio is", 12_500L + 27 * 250, run.shown.last())
    }

    @Test fun reportsThatAgreeWithTheAudioMoveNothing() {
        val clock = RelayPosition()
        val first = clock.position(playing, 1_000_000, 1_002_500, true)
        // A heartbeat 30 s on, 300 ms off from the audio's own clock.
        val report = playing.copy(positionMs = 40_300, positionAtMs = 1_030_000)
        val later = clock.position(report, 1_030_250, 1_032_750, true)
        assertEquals(first + 30_250, later)
    }

    @Test fun aServerReportFarFromTheAudioPlayingHereNeverMovesIt() {
        val clock = RelayPosition()
        clock.position(playing, 1_000_000, 1_002_500, true)
        val far = playing.copy(positionMs = 90_000, positionAtMs = 1_001_000)
        assertEquals("the audio's own count", 12_500L + 1_000, clock.position(far, 1_001_000, 1_003_500, true))
        val behind = playing.copy(positionMs = 4_000, positionAtMs = 1_002_000)
        assertEquals(12_500L + 2_000, clock.position(behind, 1_002_000, 1_004_500, true))
    }

    @Test fun pausedItHoldsWhereTheAudioStoppedWhateverTheServerSays() {
        val clock = RelayPosition()
        val heard = clock.position(playing, 1_005_000, 1_007_500, true)
        assertEquals(17_500L, heard)
        // Paused: Music Assistant's own position for it is its clock's, 2.5 s behind the audio.
        val paused = playing.copy(wantsToPlay = false, positionMs = 15_000, positionAtMs = null, placed = placed("srv1/a", heard, 1))
        assertEquals(heard, clock.position(paused, 1_006_000, null, false))
        assertEquals(heard, clock.position(paused, 1_060_000, null, false))
    }

    @Test fun resumingTheHeldAudioPlaysOnFromWhereItPaused() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val paused = playing.copy(wantsToPlay = false, positionMs = 15_000, positionAtMs = null, placed = placed("srv1/a", 17_500, 1))
        clock.position(paused, 1_006_000, null, false)
        // A minute later the same audio plays on from its buffer; Music Assistant reports where it restarts.
        val resumed = paused.copy(wantsToPlay = true, positionMs = 15_000, positionAtMs = 1_066_000)
        assertEquals(17_500L, clock.position(resumed, 1_066_000, 1_007_500, true))
        assertEquals(18_000L, clock.position(resumed, 1_066_500, 1_008_000, true))
    }

    @Test fun aResumeOnANewPlaylistStartsWhereThisDevicePutItNotWhereTheServerLags() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val paused = playing.copy(wantsToPlay = false, stream = null, positionAtMs = null, placed = placed("srv1/a", 17_500, 1))
        clock.position(paused, 1_006_000, null, false)
        val resumed = playing.copy(
            stream = RelayStream("http://home/h1/3/master.m3u8?mt=t", "/h1/3/master.m3u8"),
            positionMs = 15_000, positionAtMs = 1_070_000,
            placed = placed("srv1/a", 17_000, 2), moved = 1,
        )
        assertEquals(17_000L, clock.position(resumed, 1_070_000, 1_072_500, true))
        assertEquals(17_250L, clock.position(resumed, 1_070_250, 1_072_750, true))
    }

    @Test fun aSeekTargetHoldsWhileTheNewAudioComesAndTheAudioStartsThere() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val seeking = playing.copy(stream = null, positionMs = 120_000, positionAtMs = null, moved = 1, placed = placed("srv1/a", 120_000, 1))
        assertEquals(120_000L, clock.position(seeking, 1_005_100, null, false))
        // The server still reports the old place, then a place of its own near the target.
        val stale = seeking.copy(positionMs = 17_000, positionAtMs = 1_005_200)
        assertEquals(120_000L, clock.position(stale, 1_005_600, null, false))
        val arrived = stale.copy(stream = RelayStream("http://home/h1/2/master.m3u8?mt=t", "/h1/2/master.m3u8"), positionMs = 118_000, positionAtMs = 1_007_000)
        assertEquals(120_000L, clock.position(arrived, 1_008_000, 1_010_500, true))
        assertEquals(120_250L, clock.position(arrived.copy(positionMs = 125_000), 1_008_250, 1_010_750, true))
    }

    @Test fun aSkipShowsTheNextSongAtItsStartAtOnce() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val next = playing.copy(index = 1, stream = null, positionMs = 45_000, positionAtMs = 1_005_000, moved = 2, placed = placed("srv1/b", 0, 2))
        assertEquals(0L, clock.position(next, 1_005_200, null, false))
        assertEquals(0L, clock.position(next, 1_007_200, null, false))
    }

    @Test fun theNextSongInTheSameAudioStartsWhereTheLastOneRanOut() {
        val clock = RelayPosition()
        clock.position(playing.copy(positionMs = 195_000), 1_000_000, 1_002_500, true)
        // 3.5 s on, the server says song B plays; its report would put it 5 s further on.
        val changed = playing.copy(index = 1, positionMs = 0, positionAtMs = 1_000_000)
        assertEquals(1_000L, clock.position(changed, 1_003_500, 1_006_000, true))
    }

    @Test fun theSameSongAtAnotherPlaceInANewlyReadQueueRunsOn() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val reread = playing.copy(items = listOf(items[1]) + items, index = 1)
        assertEquals(18_000L, clock.position(reread, 1_005_500, 1_008_000, true))
    }

    @Test fun repeatingOneSongItStartsOverWhereItsLengthRunsOut() {
        val clock = RelayPosition()
        val repeating = playing.copy(repeat = "one", positionMs = 195_000)
        assertEquals(197_500L, clock.position(repeating, 1_000_000, 1_002_500, true))
        assertEquals(1_000L, clock.position(repeating, 1_003_500, 1_006_000, true))
        assertEquals(1_250L, clock.position(repeating, 1_003_750, 1_006_250, true))
    }

    @Test fun aSeekInWhatIsBufferedMovesBackAndRunsOnFromThere() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val back = playing.copy(placed = placed("srv1/a", 14_000, 1))
        // The player went back 3.5 s in the same playlist: its program date says so.
        assertEquals(14_000L, clock.position(back, 1_005_100, 1_004_000, true))
        assertEquals(14_250L, clock.position(back, 1_005_350, 1_004_250, true))
    }

    @Test fun aNewPlaylistNobodyAskedForHereTakesTheServersWord() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        // Someone seeked on the server's own app: a new playlist and the server's report of it.
        val elsewhere = playing.copy(stream = RelayStream("http://home/h1/2/master.m3u8?mt=t", "/h1/2/master.m3u8"), positionMs = 60_000, positionAtMs = 1_010_000)
        assertEquals(60_000L + 2_500, clock.position(elsewhere, 1_010_000, 1_012_500, true))
    }

    @Test fun theAudioHeldMapsToTheSongBothWays() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        assertEquals(20_000L, clock.contentAt(1_010_000, "/h1/1/master.m3u8"))
        assertEquals(1_010_000L, clock.dateOf(20_000, "/h1/1/master.m3u8"))
        assertEquals(null, clock.contentAt(1_010_000, "/h1/9/master.m3u8"))
    }

    @Test fun aPlaylistTakingOverCarriesOnFromWhereItWasGivenWay() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val splice = "/h1/2/master.m3u8"
        clock.continueOn(splice, 24_000)
        assertEquals(24_000L, clock.position(playing, 1_012_000, 1_030_000, true, stream = splice))
        assertEquals(24_500L, clock.position(playing, 1_012_500, 1_030_500, true, stream = splice))
    }

    @Test fun beforeAnyAudioItShowsWhereTheSongStartsWithoutRunningOn() {
        val clock = RelayPosition()
        val waiting = playing.copy(stream = null, positionMs = 30_000)
        assertEquals(30_000L, clock.position(waiting, 1_010_000, null, false))
        assertEquals(30_000L, clock.position(waiting, 1_012_000, null, false))
    }
}
