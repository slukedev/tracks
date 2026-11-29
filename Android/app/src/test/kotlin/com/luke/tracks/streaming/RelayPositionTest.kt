package com.luke.tracks.streaming

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The position the relay player shows, sampled as the session would: four times a second, with
 * the audio's program date while it plays. The phone hears the relay about 2.5 s ahead of Music
 * Assistant's clock (the server publishes audio before its timestamp, and the player starts at
 * the first segment), while the relay's latency says 4 s behind.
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

    @Test fun aReportFarFromTheAudioIsARealMove() {
        val clock = RelayPosition()
        clock.position(playing, 1_000_000, 1_002_500, true)
        val moved = playing.copy(positionMs = 90_000, positionAtMs = 1_001_000)
        assertEquals(90_000L + 2_500, clock.position(moved, 1_001_000, 1_003_500, true))
    }

    @Test fun pausedItHoldsWhereTheAudioStopped() {
        val clock = RelayPosition()
        val heard = clock.position(playing, 1_005_000, 1_007_500, true)
        assertEquals(17_500L, heard)
        // Paused: Music Assistant's own position for it is its clock's, 2.5 s behind the audio.
        val paused = playing.copy(wantsToPlay = false, stream = null, positionMs = 15_000, positionAtMs = null)
        assertEquals(heard, clock.position(paused, 1_006_000, null, false))
        assertEquals(heard, clock.position(paused, 1_060_000, null, false))
        // Resumed: Music Assistant plays on from its own position, and the bar follows the audio.
        val resumed = playing.copy(stream = RelayStream("http://home/h1/3/master.m3u8?mt=t", "/h1/3/master.m3u8"), positionMs = 15_000, positionAtMs = 1_070_000)
        assertEquals(15_000L + 2_500, clock.position(resumed, 1_070_000, 1_072_500, true))
    }

    @Test fun aSeekOrASkipAskedForHereStartsOver() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val seeking = playing.copy(stream = null, positionMs = 120_000, positionAtMs = null, moved = 1)
        assertEquals(120_000L, clock.position(seeking, 1_005_100, null, false))
        val next = playing.copy(index = 1, stream = null, positionMs = 0, positionAtMs = null, moved = 2)
        assertEquals(0L, clock.position(next, 1_005_200, null, false))
    }

    @Test fun theNextSongShowsWhereItIsHeard() {
        val clock = RelayPosition()
        clock.position(playing, 1_005_000, 1_007_500, true)
        val changed = playing.copy(index = 1, positionMs = 0, positionAtMs = 1_190_000)
        assertEquals(2_500L, clock.position(changed, 1_190_000, 1_192_500, true))
    }

    @Test fun beforeAnyAudioItShowsWhereTheSongStartsWithoutRunningOn() {
        val clock = RelayPosition()
        val waiting = playing.copy(stream = null, positionMs = 30_000)
        assertEquals(30_000L, clock.position(waiting, 1_010_000, null, false))
        assertEquals(30_000L, clock.position(waiting, 1_012_000, null, false))
    }
}
