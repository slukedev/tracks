package com.luke.tracks.speakers

import android.net.Uri
import com.luke.tracks.library.ServerLibrary
import com.luke.tracks.library.trackside.TracksideError
import com.luke.tracks.playback.PlayableSong
import com.luke.tracks.playback.PlayerState
import com.luke.tracks.playback.QueueOrigin
import com.luke.tracks.streaming.CatalogMedia
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Every play going to the chosen speaker, from wherever it starts. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class SpeakerRouterTest {
    private class FakeLocal(override var state: PlayerState = PlayerState()) : LocalPlayer {
        override var positionMs = 0L
        val playedHere = mutableListOf<List<String>>()
        var playing = false
        var paused = 0
        var resumed = 0

        override fun playHere(songs: List<PlayableSong>, startIndex: Int, origin: QueueOrigin?, shuffle: Boolean) {
            playedHere += songs.map { it.mediaId }
            playing = true
        }
        override fun pause(): Boolean {
            paused++
            return playing.also { playing = false }
        }
        override fun resume() {
            resumed++
            playing = true
        }
    }

    private fun song(mediaId: String, title: String = mediaId) =
        PlayableSong(mediaId, Uri.parse("https://tracks.link/$mediaId"), title, "Mara Solis", "Glasshouse Weather", null, 214_000, "id-$mediaId")

    private fun server(id: String) = song(ServerLibrary.mediaId(SERVER, id))

    private fun TestScope.setUp(client: FakeClient = FakeClient(), local: FakeLocal = FakeLocal(), relay: Boolean? = null): Triple<SpeakersRepository, SpeakerRouter, FakeLocal> {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val repository = SpeakersRepository(
            scope = backgroundScope,
            clientFor = { client },
            store = MemoryStore(),
            now = { START.plusMillis(testScheduler.currentTime) },
            io = dispatcher,
            work = dispatcher,
        ).also {
            it.watchServers(MutableStateFlow(listOf(SpeakerServer(SERVER, "Home"))))
            it.connected(SERVER)
            runCurrent()
        }
        val router = SpeakerRouter(repository, CoroutineScope(backgroundScope.coroutineContext + dispatcher), local, relayTo = { relay })
        return Triple(repository, router, local)
    }

    private fun TestScope.said(repository: SpeakersRepository): List<SpeakerMessage> {
        val lines = mutableListOf<SpeakerMessage>()
        backgroundScope.launch(StandardTestDispatcher(testScheduler)) { repository.messages.toList(lines) }
        runCurrent()
        return lines
    }

    @Test fun withNothingChosenItPlaysHere() = runTest {
        val (_, router, _) = setUp()
        assertFalse(router.play(listOf(server("a")), 0, null, false))
    }

    @Test fun aNewQueueGoesStraightToTheChosenSpeaker() = runTest {
        val client = FakeClient()
        val (repository, router, local) = setUp(client)
        repository.choose(KITCHEN)
        runCurrent()
        val songs = listOf(server("a"), server("b"), server("c"))
        assertTrue(router.play(songs, 1, QueueOrigin("Glasshouse Weather", QueueOrigin.Kind.Album), false))
        runCurrent()
        val request = client.requests.single()
        assertEquals(listOf("a", "b", "c"), request.items.map { it.songId })
        assertEquals(1, request.startIndex)
        assertEquals("album", request.context!!.kind)
        assertTrue("nothing started here", local.playedHere.isEmpty())
        assertEquals(KITCHEN, repository.state.value.active)
    }

    @Test fun servicesSongsGoThereToo() = runTest {
        val client = FakeClient()
        val (repository, router, _) = setUp(client)
        repository.choose(KITCHEN)
        runCurrent()
        router.play(listOf(song(CatalogMedia.mediaId(SERVER, "mc1.t1")), server("b")), 0, QueueOrigin("Discover Weekly", QueueOrigin.Kind.Playlist), false)
        runCurrent()
        val request = client.requests.single()
        assertEquals("mc1.t1", request.items[0].ref)
        assertEquals("b", request.items[1].songId)
    }

    @Test fun whatTheServerCantPlayPlaysHereAndThisDeviceIsChosenAgain() = runTest {
        val client = FakeClient()
        val (repository, router, local) = setUp(client)
        val said = said(repository)
        repository.choose(KITCHEN)
        runCurrent()
        assertTrue(router.play(listOf(song("local:1")), 0, null, false))
        runCurrent()
        assertTrue(client.requests.isEmpty())
        assertEquals(listOf(listOf("local:1")), local.playedHere)
        assertNull(repository.state.value.active)
        assertEquals(listOf("That can't play on Kitchen."), said.map { it.text })
    }

    @Test fun aSpeakerThatRefusesItLeavesItPlayingHere() = runTest {
        val client = FakeClient().apply { refusal = TracksideError.Server(409, "conflict", "", reason = "speaker_offline") }
        val (repository, router, local) = setUp(client)
        repository.choose(KITCHEN)
        runCurrent()
        router.play(listOf(server("a")), 0, null, false)
        runCurrent()
        assertEquals(listOf(listOf(ServerLibrary.mediaId(SERVER, "a"))), local.playedHere)
        assertNull(repository.state.value.active)
    }

    @Test fun musicStartingHereMovesToTheSpeakerFromWhereItIs() = runTest {
        val client = FakeClient()
        val local = FakeLocal(PlayerState(queue = listOf(server("a"), server("b")), index = 1, isPlaying = true)).apply {
            playing = true
            positionMs = 42_000
        }
        val (repository, router, _) = setUp(client, local)
        repository.choose(KITCHEN)
        runCurrent()
        router.followLocal()
        runCurrent()
        val request = client.requests.single()
        assertEquals(1, request.startIndex)
        assertEquals(42_000L, request.positionMs)
        assertEquals("paused here once the speaker took it", 1, local.paused)
        assertFalse(local.playing)
    }

    @Test fun theRelayMovesItsOwnSessionThere() = runTest {
        val client = FakeClient()
        val (repository, router, _) = setUp(client, relay = true)
        repository.choose(KITCHEN)
        runCurrent()
        router.followLocal()
        runCurrent()
        assertTrue("the relay moved it, not a new queue", client.requests.isEmpty())
        assertEquals(KITCHEN, repository.state.value.active)
    }

    @Test fun upNextAndAddGoToTheSpeakersQueue() = runTest {
        val client = FakeClient()
        val (repository, router, local) = setUp(client)
        repository.choose(KITCHEN)
        runCurrent()
        assertTrue(router.playNext(server("n")))
        assertTrue(router.addToQueue(server("q")))
        runCurrent()
        assertEquals(listOf("next", "add"), client.requests.map { it.mode })
        assertEquals(listOf("n", "q"), client.requests.map { it.items.single().songId })
        assertTrue(local.playedHere.isEmpty())
    }

    @Test fun choosingThisDeviceAgainPlaysHere() = runTest {
        val (repository, router, _) = setUp()
        repository.choose(KITCHEN)
        runCurrent()
        repository.releaseNow()
        assertFalse(router.play(listOf(server("a")), 0, null, false))
    }
}
