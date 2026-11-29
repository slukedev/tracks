package com.luke.tracks.streaming

import com.luke.tracks.library.ServerLibrary
import com.luke.tracks.library.trackside.TracksideCatalogSearch
import com.luke.tracks.library.trackside.TracksideCatalogServices
import com.luke.tracks.library.trackside.TracksideClient
import com.luke.tracks.library.trackside.TracksideError
import com.luke.tracks.library.trackside.TracksideEvent
import com.luke.tracks.library.trackside.TracksideJson
import com.luke.tracks.library.trackside.TracksideRelayRequest
import com.luke.tracks.library.trackside.TracksideRelaySession
import com.luke.tracks.library.trackside.TracksideSpeaker
import com.luke.tracks.library.trackside.TracksideSpeakerCommand
import com.luke.tracks.library.trackside.TracksideSpeakerPatch
import com.luke.tracks.library.trackside.TracksideSpeakerPlayRequest
import com.luke.tracks.library.trackside.TracksideSpeakerPlayback
import com.luke.tracks.library.trackside.TracksideSpeakerQueue
import com.luke.tracks.library.trackside.SpeakerEvents
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

private fun fixture(name: String): String =
    requireNotNull(RelayEngineTest::class.java.classLoader!!.getResource("trackside/$name")) { name }.readText()

internal const val SERVER = "srv1"

/** A relay server in memory: every generation has its own playlist path, as the contract says. */
internal class FakeRelay : RelayClient {
    val sent = mutableListOf<String>()
    var generation = 0L
    var state = "starting"
    var tier = "lossless"
    var failStart: Throwable? = null
    /** Whether a command's 202 carries the new session (else only a later read or event does). */
    var answersWithRelay = true
    var ended: String? = null
    /** Music Assistant takes plays and sends no audio, so no generation begins. */
    var silent = false

    fun session(): TracksideRelaySession {
        if (ended != null) return TracksideRelaySession(id = "h1", speakerId = "o1", state = "ended", endedReason = ended, generation = generation, tier = tier)
        // Before audio and while paused, the playlist named is the next generation's.
        val named = if (state == "playing") generation else generation + 1
        return TracksideRelaySession(id = "h1", speakerId = "o1", state = state, generation = generation, tier = tier, stream = TracksideRelaySession.Stream(hls = "/api/v1/relay/h1/$named/master.m3u8"))
    }

    private fun answer(action: String) = TracksideSpeakerCommand(action, "j${sent.size}", null, TracksideSpeaker(id = "o1", kind = "phone"), session().takeIf { answersWithRelay })

    override suspend fun start(request: TracksideRelayRequest): TracksideRelaySession {
        failStart?.let { throw it }
        sent += "start:${request.tier}:${request.play?.items?.size ?: 0}"
        ended = null
        if (request.play != null && !silent) { generation += 1; state = "playing" } else state = "ready"
        tier = request.tier
        return session()
    }
    override suspend fun session(id: String) = session()
    override suspend fun setTier(id: String, tier: String): TracksideRelaySession {
        sent += "tier:$tier"
        this.tier = tier
        if (state == "playing") generation += 1
        return session()
    }
    override suspend fun end(id: String) { sent += "end" }
    override suspend fun playback(speakerId: String, command: TracksideSpeakerPlayback): TracksideSpeakerCommand {
        if (ended != null) throw TracksideError.Server(409, "conflict", "", reason = "relay_ended")
        sent += command.action + (command.positionMs?.let { ":$it" } ?: "") + (command.itemId?.let { ":$it" } ?: "")
        when (command.action) {
            "pause" -> state = "paused"
            else -> { generation += 1; state = "playing" }
        }
        return answer(command.action)
    }
    override suspend fun patch(speakerId: String, patch: TracksideSpeakerPatch): TracksideSpeakerCommand { sent += "patch"; return answer("patch") }
    override suspend fun play(speakerId: String, request: TracksideSpeakerPlayRequest): TracksideSpeakerCommand {
        sent += "play:${request.mode}:${request.items.size}"
        if (request.mode == "replace" && !silent) { generation += 1; state = "playing" }
        return answer("play")
    }
    override suspend fun transfer(speakerId: String, to: String): TracksideSpeakerCommand { sent += "transfer:$to"; state = "paused"; return answer("transfer") }
    override suspend fun speaker(speakerId: String) = TracksideSpeaker(id = "o1", kind = "phone")
    override suspend fun queue(speakerId: String, limit: Int, history: Int) = TracksideSpeakerQueue(id = "o1")
    override suspend fun streamUrl(hls: String, fresh: Boolean) = "http://home$hls?mt=${if (fresh) "new" else "t"}"
    override val clockSkewMs: Long = 0
}

@OptIn(ExperimentalCoroutinesApi::class)
class RelayEngineTest {
    private fun TestScope.engine(relay: FakeRelay): RelayEngine {
        val dispatcher = StandardTestDispatcher(testScheduler)
        return RelayEngine(backgroundScope, { relay }, { "Pixel" }, now = { Instant.ofEpochMilli(testScheduler.currentTime) }, io = dispatcher, work = dispatcher)
    }

    private val kept = CatalogMedia.request(
        listOf(CatalogMedia.mediaId(SERVER, "mc1.a"), ServerLibrary.mediaId(SERVER, "s1"), CatalogMedia.mediaId(SERVER, "mc1.b")),
        startIndex = 0, serverId = SERVER,
    )!!

    private val preview = listOf(
        RelayItem("", CatalogMedia.mediaId(SERVER, "mc1.a"), "A", "X", null, null, 200_000, "b1"),
        RelayItem("", ServerLibrary.mediaId(SERVER, "s1"), "S", "X", null, null, 200_000, null),
        RelayItem("", CatalogMedia.mediaId(SERVER, "mc1.b"), "B", "X", null, null, 200_000, "b1"),
    )

    @Test fun playingStartsASessionAndPlaysItsFirstGeneration() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, mapOf("b1" to "Spotify"))
        runCurrent()
        val status = engine.status.value
        assertEquals(listOf("start:lossless:3"), relay.sent)
        assertTrue(status.wantsToPlay)
        assertEquals("o1", status.speakerId)
        assertEquals("http://home/api/v1/relay/h1/1/master.m3u8?mt=t", status.stream!!.url)
        assertEquals("A", status.current!!.title)
    }

    @Test fun aSkipNeverPlaysWhatWasBufferedBefore() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val first = engine.status.value.stream!!.hls
        relay.answersWithRelay = false
        engine.next()
        runCurrent()
        // At once: the next song shows, and the old playlist is let go before any answer.
        assertEquals("S", engine.status.value.current!!.title)
        assertNull("nothing plays until the server names a new playlist", engine.status.value.stream)
        advanceTimeBy(1_600)
        runCurrent()
        val second = engine.status.value.stream!!.hls
        assertNotEquals(first, second)
        assertEquals("/api/v1/relay/h1/2/master.m3u8", second)
    }

    @Test fun pauseStopsAtOnceAndResumeTakesTheNextGeneration() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.pause()
        runCurrent()
        assertFalse(engine.status.value.wantsToPlay)
        assertNull(engine.status.value.stream)
        assertEquals("pause", relay.sent.last())
        engine.resume()
        runCurrent()
        assertTrue(engine.status.value.wantsToPlay)
        // The paused session named generation 2 already; the resumed one plays it, never generation 1 again.
        assertEquals("/api/v1/relay/h1/2/master.m3u8", engine.status.value.stream!!.hls)
        assertEquals("play", relay.sent.last())
    }

    @Test fun pauseHoldsWhereThePlayerHeardItAndAMoveStartsTheShownPositionOver() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val started = engine.status.value.moved
        engine.pause(heardMs = 12_345)
        runCurrent()
        assertEquals(12_345L, engine.status.value.positionMs)
        assertEquals("a pause is no move", started, engine.status.value.moved)
        engine.seek(30_000)
        runCurrent()
        assertTrue(engine.status.value.moved > started)
    }

    @Test fun pauseKeepsTheAudioHeldAndResumePlaysOnFromItWhileMusicAssistantStartsWhereItEnds() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val first = engine.status.value.stream!!
        engine.streamPlaying(first.url)
        engine.pause(heardMs = 12_345)
        runCurrent()
        assertFalse(engine.status.value.wantsToPlay)
        assertEquals("the player keeps what it holds, paused", first, engine.status.value.stream)
        assertEquals("pause", relay.sent.last())
        engine.resume(heldUntilMs = 18_700)
        runCurrent()
        val resumed = engine.status.value
        assertTrue(resumed.wantsToPlay)
        assertEquals("the held audio plays at once", first, resumed.stream)
        assertEquals(18_000L, resumed.spliceAtMs)
        assertEquals("Music Assistant plays on from where the held audio ends, in whole seconds", "seek:18000", relay.sent.last())
        val next = resumed.next!!
        assertEquals("/api/v1/relay/h1/2/master.m3u8", next.hls)
        engine.spliced(next.url, 18_000)
        runCurrent()
        val after = engine.status.value
        assertEquals(next, after.stream)
        assertNull(after.next)
        assertNull(after.spliceAtMs)
        assertEquals(18_000L, after.placed!!.positionMs)
    }

    @Test fun resumeWithNothingHeldPlaysOnFromWhereItPausedNotWhereMusicAssistantLags() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.pause(heardMs = 42_600)
        runCurrent()
        val moved = engine.status.value.moved
        engine.resume()
        runCurrent()
        val resumed = engine.status.value
        assertEquals("seek:42000", relay.sent.last())
        assertEquals(42_000L, resumed.placed!!.positionMs)
        assertTrue("the shown position starts over where the new audio starts", resumed.moved > moved)
        assertEquals("/api/v1/relay/h1/2/master.m3u8", resumed.stream!!.hls)
    }

    @Test fun aSeekWhilePausedMovesOnlyHereUntilPlayAsksForIt() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.pause(heardMs = 5_000)
        runCurrent()
        engine.seek(90_500)
        runCurrent()
        assertEquals("pause", relay.sent.last())
        assertEquals(90_000L, engine.status.value.placed!!.positionMs)
        engine.resume()
        runCurrent()
        assertEquals("seek:90000", relay.sent.last())
    }

    @Test fun aSeekInWhatThePlayerHoldsAsksTheServerNothing() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val stream = engine.status.value.stream
        val sent = relay.sent.toList()
        engine.seekHere(14_200)
        runCurrent()
        assertEquals(sent, relay.sent)
        assertEquals(stream, engine.status.value.stream)
        assertEquals(14_200L, engine.status.value.placed!!.positionMs)
    }

    @Test fun aSkipShowsTheNextSongAtItsStartAndAReportFromBeforeItNeverPullsItBack() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.next()
        runCurrent()
        assertEquals("S", engine.status.value.current!!.title)
        assertEquals(0L, engine.status.value.placed!!.positionMs)
        assertEquals(ServerLibrary.mediaId(SERVER, "s1"), engine.status.value.placed!!.mediaId)
        // Music Assistant hasn't moved yet: its report still names song A, 40 s in.
        val stale = TracksideSpeaker(
            id = "o1", kind = "phone", revision = 5,
            playback = TracksideSpeaker.Playback(state = "playing", positionMs = 40_000, positionAt = "2026-01-01T00:00:00Z"),
            nowPlaying = TracksideSpeaker.NowPlaying(title = "A", ref = "mc1.a"),
        )
        engine.handle(SERVER, TracksideEvent(SpeakerEvents.UPDATED, TracksideJson.encodeToString(TracksideSpeaker.serializer(), stale)))
        runCurrent()
        assertEquals("S", engine.status.value.current!!.title)
        // Now it has: song S.
        val moved = stale.copy(revision = 6, nowPlaying = TracksideSpeaker.NowPlaying(title = "S", songId = "s1"))
        engine.handle(SERVER, TracksideEvent(SpeakerEvents.UPDATED, TracksideJson.encodeToString(TracksideSpeaker.serializer(), moved)))
        runCurrent()
        assertEquals("S", engine.status.value.current!!.title)
        assertEquals(1, engine.status.value.index)
    }

    @Test fun playStraightAfterANewQueueStartsOneSession() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        val shown = engine.play(SERVER, kept, preview, emptyMap())
        engine.resume()
        runCurrent()
        assertTrue("shown before the network answered", shown.isCompleted)
        assertEquals(listOf("start:lossless:3"), relay.sent)
    }

    @Test fun pausedWhileStartingTellsTheServerAndPlaysNothing() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        engine.pause()
        runCurrent()
        assertEquals(listOf("start:lossless:3", "pause"), relay.sent)
        assertNull(engine.status.value.stream)
        assertFalse(engine.status.value.wantsToPlay)
    }

    @Test fun aSeekSendsThePositionAndShowsItAtOnce() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.seek(90_000)
        runCurrent()
        assertEquals("seek:90000", relay.sent.last())
        assertEquals(90_000L, engine.status.value.placed!!.positionMs)
        assertEquals("/api/v1/relay/h1/2/master.m3u8", engine.status.value.stream!!.hls)
    }

    @Test fun anIdleSessionStartsAgainWhenPlayed() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.pause()
        runCurrent()
        relay.ended = "idle"
        engine.handle(SERVER, TracksideEvent("relay", TracksideJson.encodeToString(TracksideRelaySession.serializer(), relay.session())))
        runCurrent()
        assertEquals(RelayStatus.Phase.Ended, engine.status.value.phase)
        engine.resume()
        runCurrent()
        assertEquals(listOf("start:lossless:3", "pause", "start:lossless:0", "play"), relay.sent)
        assertTrue(engine.status.value.wantsToPlay)
        assertTrue(engine.status.value.stream != null)
    }

    @Test fun aNetworkChangeMovesTheTierOnceItSettles() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val before = engine.status.value.stream!!.hls
        engine.preferTier(cellular = true, serverSendsCellular = true)
        engine.preferTier(cellular = false, serverSendsCellular = true)
        engine.preferTier(cellular = true, serverSendsCellular = true)
        advanceTimeBy(2_100)
        runCurrent()
        assertEquals(listOf("tier:cellular"), relay.sent.filter { it.startsWith("tier") })
        assertEquals("cellular", engine.status.value.tier)
        assertNotEquals("a tier change is a new generation", before, engine.status.value.stream!!.hls)

        // A server without an encoder is never asked for cellular.
        val plain = FakeRelay()
        val other = engine(plain)
        other.preferTier(cellular = true, serverSendsCellular = false)
        advanceTimeBy(2_100)
        other.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        assertEquals("start:lossless:3", plain.sent.first())
    }

    @Test fun aRefusedPlaylistIsLoadedAgainWithAFreshToken() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val stream = engine.status.value.stream!!
        engine.streamFailed(stream.url, 403)
        runCurrent()
        assertEquals(stream.hls, engine.status.value.stream!!.hls)
        assertEquals("http://home${stream.hls}?mt=new", engine.status.value.stream!!.url)
        assertEquals(1, engine.status.value.stream!!.attempt)
    }

    @Test fun theServerSayingNoIsShownInPlainWords() = runTest {
        val relay = FakeRelay().apply { failStart = TracksideError.Server(409, "conflict", "", reason = "relay_limit", limit = 3) }
        val engine = engine(relay)
        val said = mutableListOf<String>()
        backgroundScope.launchCollect(engine) { said += it }
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        assertEquals(RelayStatus.Phase.Failed, engine.status.value.phase)
        assertFalse(engine.status.value.wantsToPlay)
        assertTrue(said.single(), said.single().contains("as many devices"))
        relay.failStart = TracksideError.CatalogUnavailable(10)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        assertEquals("Music services aren't available right now.", said.last())
    }

    @Test fun aSessionOpenedAheadTakesTheFirstSongWithoutStartingAgain() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.warm(SERVER)
        runCurrent()
        assertEquals("nothing plays yet", RelayStatus.Phase.Idle, engine.status.value.phase)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        assertEquals(listOf("start:lossless:0", "play:replace:3"), relay.sent)
        assertTrue(engine.status.value.wantsToPlay)
    }

    @Test fun aSongSkippedToBeforeItWasSentIsAddedNextThenPlayed() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val pick = RelayItem("", CatalogMedia.mediaId(SERVER, "mc1.c"), "C", "X", null, null, 200_000, "b1")
        engine.enqueue(listOf(TracksideSpeakerPlayRequest.Item(ref = "mc1.c")), listOf(pick), next = false, skip = true)
        runCurrent()
        assertEquals(listOf("play:next:1", "next"), relay.sent.takeLast(2))
        assertEquals("C", engine.status.value.current!!.title)
    }

    @Test fun aCommandTheServerCouldntCarryOutSaysSoAndStopsWaiting() = runTest {
        val relay = FakeRelay().apply { answersWithRelay = false }
        val engine = engine(relay)
        val said = mutableListOf<String>()
        backgroundScope.launchCollect(engine) { said += it }
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.next()
        runCurrent()
        engine.handle(SERVER, TracksideEvent("speaker_command", """{"command_id":"j1","speaker_id":"o1","outcome":"failed","error":{"code":"command_failed"}}"""))
        runCurrent()
        assertEquals("Your server couldn't play that.", said.single())
        assertEquals(RelayStatus.Phase.Failed, engine.status.value.phase)
        advanceTimeBy(20_000)
        runCurrent()
        assertEquals("said once, not again when the wait runs out", 1, said.size)
    }

    @Test fun eachReasonTheServerGivesHasItsOwnLine() {
        fun conflict(reason: String) = RelayWords.of(TracksideError.Server(409, "conflict", "", reason = reason, serviceId = "am1"), mapOf("am1" to "Apple Music"))
        assertEquals("Sign in to Apple Music again on your server.", conflict("service_signed_out"))
        assertEquals("That song can't play from your server right now.", conflict("not_playable"))
        assertEquals("Music services aren't set up on your server.", conflict("not_set_up"))
        assertEquals("Your server couldn't play that.", conflict("failed"))
        assertEquals("Your server can't play music services on this device yet.", RelayWords.of(TracksideError.Server(422, "unsupported", "", capability = "relay")))
        assertEquals("Your server had a problem playing that.", RelayWords.of(TracksideError.Server(500, "internal", "")))
        assertEquals("That song's library is offline on your server.", RelayWords.of(TracksideError.Unavailable("library_unavailable", 30)))
        assertEquals("Music services aren't available right now.", RelayWords.of(TracksideError.SpeakersUnavailable(10)))
        assertEquals("Couldn't reach your server.", RelayWords.of(java.io.IOException("reset")))
        assertEquals("Your server took too long to start that.", RelayWords.command("timed_out"))
        // The stream: no answer, turned down, or the server's own fault.
        assertEquals("Lost the connection to your server.", RelayWords.stream(null))
        assertEquals("Your server turned the stream down.", RelayWords.stream(404))
        assertEquals("Your server couldn't start the stream.", RelayWords.stream(503))
        assertEquals("HTTP 403 (refused)", RelayWords.statusClass(403))
        assertEquals("HTTP 409 conflict not_playable", RelayWords.describe(TracksideError.Server(409, "conflict", "secret detail", reason = "not_playable")))
    }

    @Test fun everyRelayStartReasonTheServerDocumentsHasItsOwnLine() {
        fun conflict(reason: String) = RelayWords.of(TracksideError.Server(409, "conflict", "", reason = reason))
        val generic = "Couldn't play that right now"
        for (reason in listOf("relay_limit", "relay_ended", "not_set_up", "failed", "speaker_offline", "powered_off", "now_playing", "conflict", "service_signed_out", "service_busy", "not_playable")) {
            assertFalse(reason, conflict(reason).startsWith(generic))
        }
        assertEquals("Music Assistant lost this device. Play again to reconnect.", conflict("speaker_offline"))
        assertEquals("Your server can't play music services over mobile data.", RelayWords.of(TracksideError.Server(422, "unsupported", "", capability = "relay_cellular")))
        assertEquals("Music services aren't set up on your server.", RelayWords.of(TracksideError.NotFound, starting = true))
        assertEquals("That isn't available anymore.", RelayWords.of(TracksideError.NotFound))
        for (code in listOf("speakers_unavailable", "timed_out", "conflict", "command_failed")) {
            assertFalse(code, RelayWords.command(code).startsWith(generic))
        }
        assertEquals("Music Assistant lost this device. Play again to reconnect.", RelayWords.command("conflict"))
        assertEquals("Music Assistant didn't start this device in time. Your server's dashboard says why.", RelayWords.command("timed_out", starting = true))
        assertEquals("Music Assistant didn't connect to this device. Your server's dashboard says why.", RelayWords.ended("failed", beforeMusic = true))
        assertEquals("The music stopped on your server.", RelayWords.ended("failed"))
    }

    @Test fun theGenericLineCarriesOnlyTheErrorsCode() {
        assertEquals("Couldn't play that right now (HTTP 409 conflict relay_join).", RelayWords.of(TracksideError.Server(409, "conflict", "token=abc https://x", reason = "relay_join")))
        assertEquals("Couldn't play that right now (HTTP 400 bad_request).", RelayWords.of(TracksideError.Server(400, "bad_request", "name is too long.")))
        assertEquals("Couldn't play that right now (HTTP 409 idempotency_mismatch).", RelayWords.of(TracksideError.Server(409, "idempotency_mismatch", "")))
        assertEquals("Couldn't play that right now (command odd_code).", RelayWords.command("odd_code"))
        assertEquals("Couldn't play that right now (command odd_code made_up).", RelayWords.command("odd_code", reason = "made_up"))
        assertEquals("Couldn't play that right now (IllegalStateException).", RelayWords.of(IllegalStateException("secret https://x?mt=1")))
        // Anything that isn't a plain identifier, such as a reason carrying an address, is left out.
        assertEquals("Couldn't play that right now (HTTP 409 conflict).", RelayWords.of(TracksideError.Server(409, "conflict", "", reason = "https://host/?mt=secret")))
        assertEquals("Couldn't play that right now (command).", RelayWords.command(""))
    }

    @Test fun aPlayWhoseDeviceNeverJoinedSaysMusicAssistantDidntStartIt() = runTest {
        val relay = FakeRelay().apply { silent = true }
        val engine = engine(relay)
        val said = mutableListOf<String>()
        backgroundScope.launchCollect(engine) { said += it }
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.handle(SERVER, TracksideEvent("speaker_command", """{"command_id":"j1","speaker_id":"o1","outcome":"failed","error":{"code":"timed_out","message":"The phone did not join in time."}}"""))
        runCurrent()
        assertEquals("Music Assistant didn't start this device in time. Your server's dashboard says why.", said.first())
        assertEquals(RelayStatus.Phase.Failed, engine.status.value.phase)
    }

    @Test fun aPlaylistThatKeepsFailingSaysWhy() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        val said = mutableListOf<String>()
        backgroundScope.launchCollect(engine) { said += it }
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        repeat(RelayEngine.MAX_ATTEMPTS + 1) {
            engine.streamFailed(engine.status.value.stream!!.url, 502)
            runCurrent()
        }
        assertEquals("Your server couldn't start the stream.", said.single())
        assertEquals(RelayStatus.Phase.Failed, engine.status.value.phase)
    }

    @Test fun aSecondPlayBeforeAnyAudioKeepsTheGenerationThatWaitsForIt() = runTest {
        val relay = FakeRelay().apply { silent = true }
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        assertEquals("/api/v1/relay/h1/1/master.m3u8", engine.status.value.stream!!.hls)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        // Nothing of the first play was heard: its generation is where the second's audio arrives.
        assertEquals("/api/v1/relay/h1/1/master.m3u8", engine.status.value.stream!!.hls)
        assertTrue(engine.status.value.wantsToPlay)
    }

    @Test fun aGenerationHeardIsNeverPlayedAgain() = runTest {
        val relay = FakeRelay().apply { silent = true }
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val first = engine.status.value.stream!!
        // Heard before the server's answer says the generation began.
        engine.streamPlaying(first.url)
        runCurrent()
        relay.answersWithRelay = false
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        assertNull(engine.status.value.stream)
    }

    @Test fun noAudioAfterAPlaySaysMusicAssistantSentNone() = runTest {
        val relay = FakeRelay().apply { silent = true }
        val engine = engine(relay)
        val said = mutableListOf<String>()
        backgroundScope.launchCollect(engine) { said += it }
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        repeat(RelayEngine.MAX_ATTEMPTS + 1) {
            engine.streamFailed(engine.status.value.stream!!.url, 404)
            runCurrent()
        }
        assertEquals("Music Assistant didn't send any music. Your server's dashboard says why.", said.single())
        assertEquals(RelayStatus.Phase.Failed, engine.status.value.phase)
    }

    @Test fun aPlayerThatNeverJoinedSaysMusicAssistantDidntConnect() {
        assertEquals("Music Assistant didn't connect to this device. Your server's dashboard says why.", RelayWords.stalled(TracksideRelaySession.State.Starting))
        assertNull(RelayWords.stalled(TracksideRelaySession.State.Playing))
        assertEquals(3L, RelayStream.generationOf("/api/v1/relay/h1/3/master.m3u8"))
    }

    @Test fun movingToASpeakerStopsThePhone() = runTest {
        val relay = FakeRelay()
        val engine = engine(relay)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        val moved = backgroundScope.async { engine.transfer("o4j8") }
        runCurrent()
        assertTrue(moved.await())
        assertEquals("transfer:o4j8", relay.sent.last())
        assertFalse(engine.status.value.wantsToPlay)
        assertNull(engine.status.value.stream)
    }

    @Test fun theHeardPositionIsTheServersLessTheLatency() {
        val state = RelayStatus(serverId = SERVER, wantsToPlay = true, positionMs = 10_000, positionAtMs = 1_000_000, latencyMs = 4_000, items = preview)
        assertEquals(10_000L + 6_000 - 4_000, RelayClock.position(state, serverNowMs = 1_006_000))
        assertEquals("the program date wins when it's known", 10_000L + 5_500, RelayClock.position(state, 1_006_000, audibleAtMs = 1_005_500))
        assertEquals(0L, RelayClock.position(state.copy(positionMs = 0), serverNowMs = 1_001_000))
        assertEquals(7_000L, RelayClock.position(state.copy(wantsToPlay = false, positionMs = 7_000), serverNowMs = 2_000_000))
    }
}

private fun kotlinx.coroutines.CoroutineScope.launchCollect(engine: RelayEngine, block: (String) -> Unit) =
    launch(kotlinx.coroutines.Dispatchers.Unconfined) { engine.messages.collect { block(it) } }


class CatalogMediaTest {
    @Test fun mediaIdsKeepTheRefExactly() {
        val ref = "mc1.dHJhY2sfc3BvdGlmeR8wV3FkMHpBNXdOcFFuUUJHRVVIMGY0"
        val id = CatalogMedia.mediaId(SERVER, ref)
        assertEquals(SERVER to ref, CatalogMedia.parse(id))
        assertTrue(CatalogMedia.isCatalog(id))
        assertNull(CatalogMedia.parse(ServerLibrary.mediaId(SERVER, "s1")))
        assertNull(CatalogMedia.parse("catalog:$SERVER:"))
    }

    @Test fun aQueueWithAServicesSongPlaysThroughTheRelay() {
        val ids = listOf("local:12", ServerLibrary.mediaId(SERVER, "s1"), CatalogMedia.mediaId(SERVER, "mc1.a"), ServerLibrary.mediaId("other", "s9"))
        assertEquals(SERVER, CatalogMedia.relayServer(ids))
        assertNull("library songs alone stay native", CatalogMedia.relayServer(ids.filterNot(CatalogMedia::isCatalog)))
        val kept = CatalogMedia.request(ids, startIndex = 0, serverId = SERVER, positionMs = 5_000)!!
        assertEquals(listOf(TracksideSpeakerPlayRequest.Item(songId = "s1"), TracksideSpeakerPlayRequest.Item(ref = "mc1.a")), kept.request.items)
        assertEquals(listOf(1, 2), kept.positions)
        assertEquals("a phone file isn't on the server: it starts at the next song kept", 0, kept.request.startIndex)
        assertEquals(0L, kept.request.positionMs)
        val fromThird = CatalogMedia.request(ids, startIndex = 2, serverId = SERVER, positionMs = 5_000)!!
        assertEquals(1, fromThird.request.startIndex)
        assertEquals(5_000L, fromThird.request.positionMs)
    }

    @Test fun servicesPlaysKeepTheirSource() {
        assertEquals(com.luke.tracks.data.PlaySourceValue.Spotify to null, CatalogPlays.source("spotify"))
        assertEquals(com.luke.tracks.data.PlaySourceValue.Streaming to null, CatalogPlays.source("apple_music"))
        assertEquals(com.luke.tracks.data.PlaySourceValue.Other to "tidal", CatalogPlays.source("tidal"))
        assertEquals("{\"source\":\"tidal\"}", CatalogPlays.cloudFields("tidal"))
    }
}

class ServiceResultsMergeTest {
    private val services = TracksideJson.decodeFromString(TracksideCatalogServices.serializer(), fixture("catalog-services.json")).services
    private val server = StreamingServer(SERVER, "Home", TracksideClient.CatalogAccess.Play(true), StreamingServer.Status.Ok, services)

    @Test fun ownedSongsFoldIntoTheLibraryAndTheRestGroupByService() {
        val search = TracksideJson.decodeFromString(TracksideCatalogSearch.serializer(), fixture("catalog-search.json"))
        val owned = ServiceResultsMerge.merge(listOf(server to search), owned = { _, id -> id == "sdjcz08vf67h7cx28snq6" }, libraryMediaId = ServerLibrary::mediaId)
        assertTrue("Halo is yours: it isn't listed again", owned.sections.single().tracks.isEmpty())
        assertEquals(listOf("Spotify"), owned.folded[ServerLibrary.mediaId(SERVER, "sdjcz08vf67h7cx28snq6")])
        assertEquals("Spotify", owned.sections.single().service.name)
        assertEquals(1, owned.sections.single().albums.size)
        assertFalse(owned.complete)
        assertEquals(listOf("Tidal"), owned.missing)

        val notOwned = ServiceResultsMerge.merge(listOf(server to search), owned = { _, _ -> false }, libraryMediaId = ServerLibrary::mediaId)
        assertEquals(1, notOwned.sections.single().tracks.size)
        assertTrue(notOwned.folded.isEmpty())
    }

    @Test fun keysSurviveBeingSaved() {
        val key = ServiceKey(SERVER, "bqtyy4kcexcsg6wa0y4w5")
        assertEquals(key, ServiceKey.parse(key.raw))
        assertNull(ServiceKey.parse("nonsense"))
    }

    @Test fun onlySignedInServicesThatSearchAreSearched() {
        val state = StreamingState(listOf(server))
        assertEquals(listOf("Spotify", "Tidal"), state.searchable.map { it.second.name })
        assertTrue(state.offered)
        assertFalse(StreamingState().offered)
    }
}
