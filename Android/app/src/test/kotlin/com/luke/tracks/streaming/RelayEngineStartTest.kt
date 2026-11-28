package com.luke.tracks.streaming

import com.luke.tracks.library.ServerLibrary
import com.luke.tracks.library.trackside.CatalogFeatures
import com.luke.tracks.library.trackside.TracksideError
import com.luke.tracks.library.trackside.TracksideRelayRequest
import com.luke.tracks.library.trackside.TracksideRelaySession
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Instant

/** [FakeRelay] whose sessions take a moment to open, so starts can overlap as they do on a phone. */
private class SlowStarts(val relay: FakeRelay = FakeRelay()) : RelayClient by relay {
    var asked = 0

    override suspend fun start(request: TracksideRelayRequest): TracksideRelaySession {
        asked += 1
        delay(50)
        return relay.start(request)
    }
}

/** One tap opens one session and sends one play, whatever else asks for a session meanwhile. */
@OptIn(ExperimentalCoroutinesApi::class)
class RelayEngineStartTest {
    private fun TestScope.engine(client: RelayClient, hold: Boolean = false): RelayEngine {
        val dispatcher = StandardTestDispatcher(testScheduler)
        return RelayEngine(
            backgroundScope, { client }, { "Pixel" },
            features = { CatalogFeatures(hold = hold) },
            now = { Instant.ofEpochMilli(testScheduler.currentTime) }, io = dispatcher, work = dispatcher,
        )
    }

    /** Lets every start and command asked so far answer (background work isn't idle-tracked). */
    private fun TestScope.settle() {
        advanceTimeBy(200)
        runCurrent()
    }

    private val kept = CatalogMedia.request(
        listOf(CatalogMedia.mediaId(SERVER, "mc1.a"), ServerLibrary.mediaId(SERVER, "s1")),
        startIndex = 0, serverId = SERVER,
    )!!

    private val preview = listOf(
        RelayItem("", CatalogMedia.mediaId(SERVER, "mc1.a"), "A", "X", null, null, 200_000, "b1"),
        RelayItem("", ServerLibrary.mediaId(SERVER, "s1"), "S", "X", null, null, 200_000, null),
    )

    @Test fun aPlayWhileASessionOpensAheadWaitsForItAndPlaysOnIt() = runTest {
        val client = SlowStarts()
        val engine = engine(client)
        engine.warm(SERVER)
        runCurrent()
        engine.play(SERVER, kept, preview, emptyMap())
        settle()
        assertEquals(1, client.asked)
        assertEquals(listOf("start:lossless:0", "play:replace:2"), client.relay.sent.filter { it.startsWith("start") || it.startsWith("play") })
        assertEquals("o1", engine.status.value.speakerId)
    }

    @Test fun aSessionIsNeverOpenedAheadWhileAPlayOpensOne() = runTest {
        val client = SlowStarts()
        val engine = engine(client)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.warm(SERVER)
        settle()
        assertEquals(1, client.asked)
        assertEquals("start:lossless:2", client.relay.sent.first())
    }

    @Test fun theSameQueueAskedTwiceWhileStartingStartsOnce() = runTest {
        val client = SlowStarts()
        val engine = engine(client)
        engine.play(SERVER, kept, preview, emptyMap())
        runCurrent()
        engine.play(SERVER, kept, preview, emptyMap())
        engine.resume()
        settle()
        assertEquals(1, client.asked)
        assertEquals(listOf("start:lossless:2"), client.relay.sent.filter { it.startsWith("start") || it.startsWith("play") })
    }

    @Test fun thePressThatCameWithAQueueAsksNothingMoreOnceItsStartFailed() = runTest {
        val client = SlowStarts()
        client.relay.failStart = TracksideError.Server(409, "conflict", "", reason = "speaker_offline")
        val engine = engine(client)
        engine.play(SERVER, kept, preview, emptyMap())
        settle()
        assertEquals(RelayStatus.Phase.Failed, engine.status.value.phase)
        engine.resume()
        settle()
        assertEquals(1, client.asked)
        assertEquals(emptyList<String>(), client.relay.sent)
        // A press of its own later asks again.
        delay(RelayEngine.SAME_PRESS_MS)
        engine.resume()
        settle()
        assertEquals(2, client.asked)
    }

    @Test fun aQueueHeldAheadNeverPausesAPlayThatStartedMeanwhile() = runTest {
        val client = SlowStarts()
        val engine = engine(client, hold = true)
        engine.hold(SERVER, kept)
        runCurrent()
        engine.play(SERVER, kept, preview, emptyMap())
        settle()
        assertEquals(1, client.asked)
        assertEquals(listOf("start:lossless:0", "play:replace:2"), client.relay.sent.filter { it.startsWith("start") || it.startsWith("play") })
    }
}
