package com.luke.tracks.speakers

import com.luke.tracks.library.trackside.TracksideSpeaker
import com.luke.tracks.library.trackside.TracksideSpeakerPlayRequest
import com.luke.tracks.playback.PlayRouter
import com.luke.tracks.playback.PlayableSong
import com.luke.tracks.playback.PlayerState
import com.luke.tracks.playback.QueueOrigin
import com.luke.tracks.playback.RepeatChoice
import com.luke.tracks.playback.hasArtist
import com.luke.tracks.streaming.CatalogMedia
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlin.random.Random

/** This device's own player, as the router needs it. */
interface LocalPlayer {
    val state: PlayerState
    val positionMs: Long

    /** Plays here, past the router. */
    fun playHere(songs: List<PlayableSong>, startIndex: Int, origin: QueueOrigin?, shuffle: Boolean)

    /** Pauses here; true when it was playing. */
    fun pause(): Boolean

    /** Plays again what was paused here. */
    fun resume()
}

/**
 * Keeps what you play on the chosen speaker. A new queue from anywhere in the app goes
 * straight there instead of starting here; music that starts here some other way (Tracks
 * Radio, a voice search, the remote's Play) moves there as it starts. What the speaker's
 * server can't play plays here, and this device is chosen again.
 */
class SpeakerRouter(
    private val repository: SpeakersRepository,
    private val scope: CoroutineScope,
    private val local: LocalPlayer,
    /** Moves this device's relay to the speaker when the relay plays on its server: its success, or null when it doesn't play there. */
    private val relayTo: suspend (SpeakerKey) -> Boolean? = { null },
    /** Whether the server can take a service's only stream from what holds it. */
    private val takeover: (serverId: String) -> Boolean = { false },
    private val random: Random = Random.Default,
) : PlayRouter {
    override fun play(songs: List<PlayableSong>, startIndex: Int, origin: QueueOrigin?, shuffle: Boolean): Boolean {
        val key = repository.state.value.active ?: return false
        if (songs.isEmpty()) return false
        scope.launch {
            val start = if (shuffle) random.nextInt(songs.size) else startIndex.coerceIn(0, songs.lastIndex)
            val built = SpeakerRouting.request(songs, start, origin, shuffle, local.state.repeat, key.serverId, takeover(key.serverId))
            if (built == null) {
                repository.cantPlay(key)
                repository.releaseNow()
                local.playHere(songs, startIndex, origin, shuffle)
                return@launch
            }
            repository.play(key, built.request, built.preview, PlayHereIfRefused(songs, startIndex, origin, shuffle))
        }
        return true
    }

    override fun playNext(song: PlayableSong): Boolean = enqueue(song, "next")

    override fun addToQueue(song: PlayableSong): Boolean = enqueue(song, "add")

    private fun enqueue(song: PlayableSong, mode: String): Boolean {
        val key = repository.state.value.active ?: return false
        // Nothing on the speaker yet: the song starts it, as it would here.
        if (repository.state.value.casting == null) return play(listOf(song), 0, null, false)
        val item = SpeakerRouting.item(song.mediaId, key.serverId)
        if (item == null) {
            repository.cantPlay(key)
            return true
        }
        repository.enqueue(key, TracksideSpeakerPlayRequest(items = listOf(item), mode = mode))
        return true
    }

    /** Music started here while a speaker is chosen: it moves there, from where it is. */
    fun followLocal() {
        val chosen = repository.state.value
        val key = chosen.active ?: return
        if (key in chosen.connecting) return
        scope.launch {
            when (relayTo(key)) {
                true -> return@launch
                false -> {
                    repository.releaseNow()
                    return@launch
                }
                null -> Unit
            }
            val state = local.state
            val built = SpeakerRouting.request(state, local.positionMs, key.serverId, takeover(key.serverId))
            if (built == null) {
                repository.cantPlay(key)
                repository.releaseNow()
                return@launch
            }
            repository.play(key, built.request, built.preview, object : LocalHandoff {
                override fun pauseForSpeaker() = local.pause()
                override fun resumeHere() = local.resume()
            })
        }
    }

    /** A queue that never started here: paused here for the speaker, and played here if it can't take it. */
    private inner class PlayHereIfRefused(
        private val songs: List<PlayableSong>,
        private val startIndex: Int,
        private val origin: QueueOrigin?,
        private val shuffle: Boolean,
    ) : LocalHandoff {
        override val notStartedHere = true

        override fun pauseForSpeaker(): Boolean = local.pause()

        override fun resumeHere() = local.playHere(songs, startIndex, origin, shuffle)
    }
}

/** A queue as the chosen speaker plays it, and what it shows before the server answers. */
object SpeakerRouting {
    data class Built(val request: TracksideSpeakerPlayRequest, val preview: TracksideSpeaker.NowPlaying?)

    /** [songs] from [start] on [serverId]'s speaker; null when none of them is there. */
    fun request(
        songs: List<PlayableSong>,
        start: Int,
        origin: QueueOrigin?,
        shuffle: Boolean,
        repeat: RepeatChoice,
        serverId: String,
        takeover: Boolean,
        positionMs: Long = 0,
    ): Built? {
        val kept = CatalogMedia.request(
            songs.map { it.mediaId }, start, serverId,
            positionMs = positionMs,
            shuffle = shuffle,
            repeat = repeat.wire,
            context = origin?.let { TracksideSpeaker.Context(kind = CastQueue.kind(it.kind), name = it.title) },
        ) ?: return null
        val request = if (takeover) kept.request.copy(takeover = true) else kept.request
        val first = kept.positions.getOrNull(request.startIndex ?: 0)?.let(songs::getOrNull)
        val item = request.items.getOrNull(request.startIndex ?: 0)
        return Built(request, first?.let { preview(it, item) })
    }

    /** What's playing here, from where it is, on [serverId]'s speaker. */
    fun request(state: PlayerState, positionMs: Long, serverId: String, takeover: Boolean): Built? =
        request(state.queue, state.index.coerceIn(0, (state.queue.size - 1).coerceAtLeast(0)), state.origin, state.shuffle, state.repeat, serverId, takeover, positionMs)

    /** One song as an item of [serverId]'s queue, or null when it isn't there. */
    fun item(mediaId: String, serverId: String): TracksideSpeakerPlayRequest.Item? =
        CatalogMedia.request(listOf(mediaId), 0, serverId)?.request?.items?.singleOrNull()

    private fun preview(song: PlayableSong, item: TracksideSpeakerPlayRequest.Item?) = TracksideSpeaker.NowPlaying(
        title = song.title,
        artist = song.artistName.takeIf { song.hasArtist },
        album = song.albumTitle,
        durationMs = song.durationMs,
        songId = item?.songId,
        ref = item?.ref,
        origin = "queue",
    )

    private val RepeatChoice.wire: String
        get() = when (this) {
            RepeatChoice.Off -> "off"
            RepeatChoice.All -> "all"
            RepeatChoice.One -> "one"
        }
}
