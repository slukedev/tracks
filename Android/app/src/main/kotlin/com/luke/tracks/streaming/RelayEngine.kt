package com.luke.tracks.streaming

import com.luke.tracks.library.ServerLibrary
import com.luke.tracks.library.trackside.CatalogFeatures
import com.luke.tracks.library.trackside.RelayEvents
import com.luke.tracks.library.trackside.SpeakerEvents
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
import com.luke.tracks.library.trackside.TracksideSpeakerTransfer
import com.luke.tracks.net.Logs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.IOException
import java.time.Instant

/** What the relay needs of one server: its Trackside client in the app, a fake in tests. */
interface RelayClient {
    suspend fun start(request: TracksideRelayRequest): TracksideRelaySession
    suspend fun session(id: String): TracksideRelaySession
    suspend fun setTier(id: String, tier: String): TracksideRelaySession
    suspend fun end(id: String)
    suspend fun playback(speakerId: String, command: TracksideSpeakerPlayback): TracksideSpeakerCommand
    suspend fun patch(speakerId: String, patch: TracksideSpeakerPatch): TracksideSpeakerCommand
    suspend fun play(speakerId: String, request: TracksideSpeakerPlayRequest): TracksideSpeakerCommand
    suspend fun transfer(speakerId: String, to: String): TracksideSpeakerCommand
    suspend fun speaker(speakerId: String): TracksideSpeaker
    suspend fun queue(speakerId: String, limit: Int, history: Int): TracksideSpeakerQueue
    suspend fun remove(speakerId: String, itemId: String): TracksideSpeakerCommand = throw TracksideError.NotFound

    /** The playlist's address at the server in use, with a media token good for a while yet. */
    suspend fun streamUrl(hls: String, fresh: Boolean): String?

    /** How far the server's clock runs ahead of this phone's. */
    val clockSkewMs: Long
}

class TracksideRelayClient(private val client: TracksideClient) : RelayClient {
    override suspend fun start(request: TracksideRelayRequest) = client.startRelay(request)
    override suspend fun session(id: String) = client.relaySession(id)
    override suspend fun setTier(id: String, tier: String) = client.setRelayTier(id, tier)
    override suspend fun end(id: String) = client.endRelay(id)
    override suspend fun playback(speakerId: String, command: TracksideSpeakerPlayback) = client.speakerPlayback(speakerId, command)
    override suspend fun patch(speakerId: String, patch: TracksideSpeakerPatch) = client.patchSpeaker(speakerId, patch)
    override suspend fun play(speakerId: String, request: TracksideSpeakerPlayRequest) = client.playOnSpeaker(speakerId, request)
    override suspend fun transfer(speakerId: String, to: String) = client.transferSpeaker(speakerId, TracksideSpeakerTransfer(to))
    override suspend fun speaker(speakerId: String) = client.speaker(speakerId)
    override suspend fun queue(speakerId: String, limit: Int, history: Int) = client.speakerQueue(speakerId, limit = limit, history = history)
    override suspend fun remove(speakerId: String, itemId: String) = client.removeFromSpeakerQueue(speakerId, itemId)
    override suspend fun streamUrl(hls: String, fresh: Boolean): String? {
        if (fresh) client.renewMediaToken() else client.freshMediaToken()
        return client.mediaUrl(hls)?.toString()
    }
    override val clockSkewMs: Long get() = client.clockSkewMs
}

/** A song in the relay's queue, as the players show it. */
data class RelayItem(
    /** The server's queue item id, for jumping to it; empty for one shown before the server answered. */
    val itemId: String,
    /** A service's song by ref, a library song by id, or the queue item itself. */
    val mediaId: String,
    val title: String,
    val artist: String?,
    val album: String?,
    val artworkId: String?,
    val durationMs: Long?,
    val serviceId: String?,
)

/** The generation the phone's player should be playing: its playlist, at the server in use. */
data class RelayStream(val url: String, val hls: String, val attempt: Int = 0) {
    companion object {
        /** The generation a playlist path names (`.../relay/<session>/<generation>/master.m3u8`); 0 when it names none. */
        fun generationOf(hls: String): Long = hls.substringBeforeLast('/').substringAfterLast('/').toLongOrNull() ?: 0
    }
}

/** What the phone's relay player is doing, as an immutable snapshot. */
data class RelayStatus(
    val serverId: String? = null,
    val phase: Phase = Phase.Idle,
    val sessionId: String? = null,
    val speakerId: String? = null,
    /** What you asked for, shown at once: the player follows it as soon as it has audio. */
    val wantsToPlay: Boolean = false,
    /** Play nothing when null: never what was buffered before a seek, a skip or a pause. */
    val stream: RelayStream? = null,
    val items: List<RelayItem> = emptyList(),
    val index: Int = 0,
    /** Where the item was at [positionAtMs] on the server's clock (MA's timeline, ahead of what's audible by [latencyMs]). */
    val positionMs: Long = 0,
    val positionAtMs: Long? = null,
    val latencyMs: Long = 4_000,
    val shuffle: Boolean = false,
    /** off, one, all. */
    val repeat: String = "off",
    val tier: String = TracksideRelaySession.Tier.LOSSLESS,
    /** Each item's service, by id, for its name and source. */
    val services: Map<String, String> = emptyMap(),
    /** Why the server ended the session, once it has. */
    val endedReason: String? = null,
    /** Bumped by every new queue, skip, jump and seek asked for here: the shown position starts over. */
    val moved: Long = 0,
    /** Where this device last put the song: what the shown position holds and starts from. Null when only the server knows. */
    val placed: Placed? = null,
    /** Resuming from the audio the player held: the playlist that takes over from [stream] at [spliceAtMs]. */
    val next: RelayStream? = null,
    /** Where in the song [stream] gives way to [next], which Music Assistant plays on from there. */
    val spliceAtMs: Long? = null,
) {
    /** A place in the song set here (a seek, a skip, a pause), for the song [mediaId] only. [seq] tells two of the same apart. */
    data class Placed(val mediaId: String, val positionMs: Long, val seq: Long)

    enum class Phase {
        Idle,
        /** Asked for; the server is joining the music to this phone. */
        Starting,
        Live,
        Paused,
        /** The server ended it (idle, restarted, revoked): playing again starts a new one. */
        Ended,
        Failed,
    }

    val current: RelayItem? get() = items.getOrNull(index)

    /** Meant to play and waiting on a playlist with audio: the one to play, or the one to take over. */
    val awaitsAudio: Boolean get() = if (spliceAtMs != null) next == null else stream == null

    val isActive: Boolean get() = serverId != null && phase != Phase.Idle && phase != Phase.Failed
}

/**
 * Plays a queue with any streaming service's song in it on this phone, through the server's
 * relay (the wire contract's section 3). Every control is applied here at once and sent as
 * a command to the relay's speaker; the server's answer, its events and re-reads correct it.
 *
 * The player never plays stale audio: a seek, a skip, a jump, a pause or a tier change
 * retires the playlist it was on, and only a playlist the server names afterwards ([RelayStream])
 * is played. A natural change of song keeps the same playlist, gapless.
 *
 * State changes on one thread of [work], network on [io]; [status] is for the player and the UI.
 */
class RelayEngine(
    private val scope: CoroutineScope,
    private val clientFor: suspend (serverId: String) -> RelayClient?,
    /** The name the server's music system shows for this phone. */
    private val deviceName: () -> String,
    /** What each server can do beyond playing, as its `/me` says. */
    private val features: (serverId: String) -> CatalogFeatures = { CatalogFeatures() },
    private val now: () -> Instant = Instant::now,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val work: CoroutineDispatcher = Dispatchers.Default.limitedParallelism(1),
) {
    private val _status = MutableStateFlow(RelayStatus())
    val status: StateFlow<RelayStatus> = _status.asStateFlow()

    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = 4, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    /** A calm line for the player to show, such as "Music services aren't available right now." */
    val messages: SharedFlow<String> = _messages.asSharedFlow()

    private val _radioFailed = MutableSharedFlow<String>(extraBufferCapacity = 1, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    /** A service radio asked for ([play] with a radio seed) that the service couldn't make: the seed's media id, for Tracks Radio to start from instead. */
    val radioFailed: SharedFlow<String> = _radioFailed.asSharedFlow()

    // Touched only on [work].
    private var session: TracksideRelaySession? = null
    private var speaker: TracksideSpeaker? = null
    private val retired = LinkedHashSet<String>()
    /** Playlists the player has played audio from: begun, so over once moved on from. */
    private val heard = LinkedHashSet<String>()
    private var preferredTier = TracksideRelaySession.Tier.LOSSLESS
    private var cellularAllowed = false
    private var serviceNames = emptyMap<String, String>()
    /** The seed of the service radio last asked for, until it plays or gives way. */
    private var radioAsked: String? = null
    /** A queue the server holds paused at its start ([hold]), for [play] to start on cue. */
    private var held: Held? = null

    private data class Held(val serverId: String, val request: TracksideSpeakerPlayRequest, val atMs: Long)
    /** Bumped by every command, so an answer to an older one doesn't undo a newer one's guess. */
    private var commands = 0L
    private var awaiting: Job? = null
    private var itemTimer: Job? = null
    private var tierJob: Job? = null
    /** The server a session was opened for ahead of its first song ([warm]), before anything plays. */
    private var warmedFor: String? = null
    /** The session being opened, while one is ([open]): any other start waits for it instead of asking again. */
    private var opening: Opening? = null
    /** When [play] was last asked, so the press that came with it ([resume]) asks nothing more. */
    private var playAskedAtMs: Long? = null

    private class Opening(val serverId: String, val play: TracksideSpeakerPlayRequest?, val answer: CompletableDeferred<TracksideRelaySession>)

    /** A session [open] gave, and whether the play asked for went with it. */
    private class Opened(val session: TracksideRelaySession, val played: Boolean)

    @Volatile private var skewMs = 0L

    private var places = 0L

    /**
     * The song a skip here moved off, until the server says it has too: its reports naming that
     * song until then are from before the skip, and showing them would pull the skip back.
     */
    private var leaving: Leaving? = null

    private class Leaving(val itemId: String, val mediaId: String, val atMs: Long)

    /** How far the audio heard runs behind the server's clock, for the playlist it was measured on. */
    @Volatile private var heardLag: Pair<String, Long>? = null

    private var moves = 0L

    private suspend fun client(): RelayClient? = _status.value.serverId?.let { clientFor(it) }?.also { skewMs = it.clockSkewMs }

    /** The server's clock now, for working out where the item is. Safe from any thread. */
    fun serverNowMs(): Long = now().toEpochMilli() + skewMs

    /**
     * The player hears the audio of [url] [lagMs] behind the server's clock (ahead, when
     * negative): measured from the playlist's program dates. Safe from any thread.
     */
    fun heard(url: String, lagMs: Long) {
        heardLag = url to lagMs
    }

    /** The lag measured on the playlist playing now, else the relay's own latency. */
    private fun latency(state: RelayStatus): Long =
        heardLag?.takeIf { it.first == state.stream?.url }?.second ?: state.latencyMs

    // MARK: Asking

    /**
     * Runs a control on [work]. The answer completes once its effect is shown (before the
     * network is asked), so a player can hold its own guess until then and no longer.
     */
    private fun control(block: suspend (shown: () -> Unit) -> Unit): Deferred<Unit> {
        val shown = CompletableDeferred<Unit>()
        scope.launch(work) {
            try {
                block { shown.complete(Unit) }
            } finally {
                shown.complete(Unit)
            }
        }
        return shown
    }

    /**
     * Plays [kept] here, showing [preview] at once. A session already going on the same server
     * is reused; one on another server ends. A service's only stream (Spotify's) is taken from
     * whatever player holds it, as the service's own apps do, where the server can. With
     * [radioOf], the one song is the seed of the service's own radio; if the service can't make
     * one, [radioFailed] says so and nothing is said.
     */
    fun play(serverId: String, kept: CatalogMedia.Kept, preview: List<RelayItem>, services: Map<String, String>, radioOf: String? = null): Deferred<Unit> = control { shown ->
        val token = ++commands
        playAskedAtMs = now().toEpochMilli()
        radioAsked = radioOf
        val request = kept.request.copy(takeover = true.takeIf { features(serverId).takeover })
        // The same queue, held at its start a moment ago: starting it is all that's left.
        val ready = held?.takeIf {
            it.serverId == serverId && radioOf == null && it.request.items == request.items &&
                it.request.startIndex == request.startIndex && now().toEpochMilli() - it.atMs < HELD_FOR_MS
        }
        held = null
        val before = _status.value
        if (before.serverId != null && before.serverId != serverId) endQuietly()
        warmedFor?.takeIf { it != serverId }?.let { other -> endWarmed(other) }
        warmedFor = null
        serviceNames = services
        retireStream()
        val start = request.startIndex ?: 0
        _status.value = RelayStatus(
            serverId = serverId,
            phase = RelayStatus.Phase.Starting,
            wantsToPlay = true,
            items = preview,
            index = start.coerceIn(0, (preview.size - 1).coerceAtLeast(0)),
            positionMs = request.positionMs ?: 0,
            positionAtMs = null,
            shuffle = request.shuffle == true,
            repeat = request.repeat ?: "off",
            tier = tier(),
            services = services,
            sessionId = session?.id,
            speakerId = session?.speakerId,
            moved = ++moves,
        ).let { it.copy(placed = place(it, request.positionMs ?: 0)) }
        leaving = null
        shown()
        val client = clientFor(serverId)?.also { skewMs = it.clockSkewMs } ?: return@control fail("Couldn't reach your server.")
        val live = session?.takeIf { !it.isEnded }
        try {
            if (live != null) {
                val answer = withContext(io) {
                    if (ready != null) client.playback(live.speakerId, TracksideSpeakerPlayback("play")) else client.play(live.speakerId, request)
                }
                if (token == commands) apply(answer, client)
            } else {
                startPlaying(client, serverId, request, token)
            }
            afterStart(client, token)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (error.isRelayEnded() && live != null) {
                // The session ended under us: a new one plays the same thing.
                session = null
                runCatching { startPlaying(client, serverId, request, token) }
                    .onSuccess { afterStart(client, token) }
                    .onFailure { fail(words(it, starting = true)) }
            } else if (radioOf != null && radioAsked == radioOf) {
                radioAsked = null
                retireStream()
                _status.value = _status.value.copy(wantsToPlay = false, phase = RelayStatus.Phase.Failed)
                _radioFailed.tryEmit(radioOf)
            } else fail(words(error, starting = live == null))
        }
    }

    /** Opens the session with [request] playing; one opened by a start already on its way gets [request] after it. */
    private suspend fun startPlaying(client: RelayClient, serverId: String, request: TracksideSpeakerPlayRequest, token: Long) {
        val opened = open(client, serverId, request)
        applySession(opened.session, client)
        if (opened.played) return
        val answer = withContext(io) { client.play(opened.session.speakerId, request) }
        if (token == commands) apply(answer, client)
    }

    /**
     * Opens this device's session on [serverId] (the server reuses a running one), one start at
     * a time: asked while another is on its way, it waits for that one, and only a [play] that
     * one didn't carry is left for the caller to send. A start on its way that fails fails the
     * same ask; a play waiting on a bare start that failed tries its own.
     */
    private suspend fun open(client: RelayClient, serverId: String, play: TracksideSpeakerPlayRequest?): Opened {
        opening?.takeIf { it.serverId == serverId }?.let { pending ->
            val same = play == null || pending.play == play
            val opened = try {
                pending.answer.await()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                // The same ask failed: it isn't sent again. A bare start's failure leaves a play to try its own.
                if (same) throw error
                null
            }
            if (opened != null && !opened.isEnded) return Opened(opened, played = same)
        }
        val answer = CompletableDeferred<TracksideRelaySession>()
        val mine = Opening(serverId, play, answer)
        opening = mine
        try {
            val opened = withContext(io) { client.start(TracksideRelayRequest(play = play, name = deviceName(), tier = tier())) }
            answer.complete(opened)
            return Opened(opened, played = true)
        } catch (error: Throwable) {
            answer.completeExceptionally(error)
            throw error
        } finally {
            if (opening === mine) opening = null
        }
    }

    private suspend fun afterStart(client: RelayClient, token: Long) {
        // Paused while it was starting: the server is told, and nothing plays.
        if (!_status.value.wantsToPlay) {
            command(client, TracksideSpeakerPlayback("pause"), changesStream = false)
            return
        }
        if (_status.value.stream == null) awaitStream()
        // Read back once the server has queued it, for when no events come (in the background).
        scope.launch(work) {
            delay(SETTLE_READ_MS)
            if (token != commands) return@launch
            refreshQueue(client)
            refreshSpeaker(client)
        }
    }

    /**
     * Opens a session on [serverId] ahead of its first song, so the music that follows a song
     * playing elsewhere starts sooner. Nothing plays until [play]; a session already open stays.
     */
    fun warm(serverId: String) {
        scope.launch(work) {
            if (_status.value.serverId != null || session?.isEnded == false || opening != null) return@launch
            val client = clientFor(serverId) ?: return@launch
            try {
                val opened = open(client, serverId, null).session
                // A play that started meanwhile has the session already.
                if (_status.value.serverId != null) return@launch
                session = opened
                warmedFor = serverId
                skewMs = client.clockSkewMs
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Logs.w("Relay: couldn't open a session ahead, ${RelayWords.describe(error)}")
            }
        }
    }

    /**
     * Has the server queue [kept] and hold it paused at its start, while a song plays elsewhere
     * (on this phone's own player), so its service has opened the stream by the time [play] is
     * asked for the same queue, and the change of player is quick. Only on a server that can,
     * with the relay not playing anything yet; anything else asks nothing.
     */
    fun hold(serverId: String, kept: CatalogMedia.Kept) {
        scope.launch(work) {
            if (_status.value.serverId != null || !features(serverId).hold) return@launch
            val client = clientFor(serverId) ?: return@launch
            try {
                val live = session?.takeIf { !it.isEnded && warmedFor == serverId }
                    ?: open(client, serverId, null).session.also {
                        if (_status.value.serverId != null) return@launch
                        session = it
                        warmedFor = serverId
                    }
                skewMs = client.clockSkewMs
                val request = kept.request.copy(hold = true, takeover = true.takeIf { features(serverId).takeover })
                withContext(io) { client.play(live.speakerId, request) }
                if (_status.value.serverId == null) held = Held(serverId, kept.request.copy(takeover = request.takeover), now().toEpochMilli())
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Logs.w("Relay: couldn't hold the next queue, ${RelayWords.describe(error)}")
            }
        }
    }

    /**
     * Adds songs after the one playing ([next]) or at the end, as the server's queue takes them.
     * With [skip], the server then moves on to the first of them, in the same order it was asked.
     */
    fun enqueue(items: List<TracksideSpeakerPlayRequest.Item>, preview: List<RelayItem>, next: Boolean, skip: Boolean = false): Deferred<Unit> = control { shown ->
        val state = _status.value
        val speakerId = state.speakerId
        if (items.isEmpty() || speakerId == null) return@control
        val updated = state.items.toMutableList().apply { if (next || skip) addAll((state.index + 1).coerceAtMost(size), preview) else addAll(preview) }
        if (skip) ++commands
        _status.value = state.copy(items = updated)
        if (skip) {
            retireStream()
            leave(state)
            val skipped = _status.value.copy(index = (state.index + 1).coerceAtMost(updated.lastIndex), positionMs = 0, positionAtMs = null, moved = ++moves)
            _status.value = skipped.copy(placed = place(skipped, 0))
            itemTimer?.cancel()
        }
        shown()
        val client = client() ?: return@control
        val added = runCatching { withContext(io) { client.play(speakerId, TracksideSpeakerPlayRequest(items, mode = if (next || skip) "next" else "add")) } }
            .onSuccess { if (!skip) apply(it, client, keepsStream = true) }
            .onFailure { say(words(it)) }
        if (skip && added.isSuccess) {
            if (session?.isEnded != false) {
                if (_status.value.wantsToPlay) restart(client)
            } else command(client, TracksideSpeakerPlayback("next"))
        }
        refreshQueue(client)
    }

    /** Whether songs already in the server's queue can be taken out again, as this server says. */
    val removesQueued: Boolean get() = _status.value.serverId?.let { features(it).queueRemove } == true

    /**
     * Takes the songs from [fromIndex] up to [toIndex] out of the server's queue, all but the
     * one playing, where the server can. Shown gone at once; the queue is read back after, as the
     * server's music system may already have the next song on its way.
     */
    fun remove(fromIndex: Int, toIndex: Int): Deferred<Unit> = control { shown ->
        val state = _status.value
        val speakerId = state.speakerId
        if (speakerId == null || !removesQueued) return@control
        val gone = (fromIndex until toIndex.coerceAtMost(state.items.size)).filter { it != state.index && state.items[it].itemId.isNotEmpty() }
        if (gone.isEmpty()) return@control
        val ids = gone.map { state.items[it].itemId }
        _status.value = state.copy(
            items = state.items.filterIndexed { i, _ -> i !in gone },
            index = state.index - gone.count { it < state.index },
        )
        shown()
        val client = client() ?: return@control
        for (id in ids) {
            try {
                withContext(io) { client.remove(speakerId, id) }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Logs.w("Relay: couldn't take a song out of the queue, ${RelayWords.describe(error)}")
            }
        }
        refreshQueue(client)
    }

    /**
     * Plays on from where it paused. [heldUntilMs]: where in the song the audio the player still
     * holds from before the pause ends, when it holds some. That audio plays at once, and Music
     * Assistant is asked to play on from where it ends ([RelayStatus.spliceAtMs]), so the
     * player can go on to its new playlist there without a gap. Without it, Music Assistant
     * plays on from where it paused here, which is ahead of where it thinks it paused.
     */
    fun resume(heldUntilMs: Long? = null): Deferred<Unit> = control { shown ->
        val state = _status.value
        // Already on its way: a second press, or play straight after a new queue, asks nothing more.
        if (state.serverId == null || (state.wantsToPlay && (state.phase == RelayStatus.Phase.Starting || state.phase == RelayStatus.Phase.Live))) return@control
        if (state.phase == RelayStatus.Phase.Failed && playAskedAtMs?.let { now().toEpochMilli() - it < SAME_PRESS_MS } == true) return@control
        ++commands
        val live = session?.takeIf { !it.isEnded }
        val here = placedHere(state)
        val length = state.current?.durationMs ?: 0
        // Music Assistant seeks in whole seconds: the held audio gives way where its whole seconds end.
        val spliceAt = heldUntilMs?.let { it / 1_000 * 1_000 }
            ?.takeIf { live != null && state.stream != null && here != null && it > here && it < length - SPLICE_END_MS }
        if (spliceAt != null && live != null) {
            _status.value = state.copy(wantsToPlay = true, phase = RelayStatus.Phase.Live, next = null, spliceAtMs = spliceAt)
            shown()
            val client = client() ?: return@control fail("Couldn't reach your server.")
            resumeAt(client, spliceAt)
            return@control
        }
        retireStream()
        val from = here?.let { it / 1_000 * 1_000 }
        _status.value = _status.value.copy(
            wantsToPlay = true,
            phase = if (state.phase == RelayStatus.Phase.Live) state.phase else RelayStatus.Phase.Starting,
            placed = from?.let { place(state, it) } ?: state.placed,
            moved = if (from != null) ++moves else state.moved,
        )
        shown()
        val client = client() ?: return@control fail("Couldn't reach your server.")
        if (live == null) {
            // Ended (idle, or the server restarted): a new session, and the server's queue plays on from here.
            restart(client)
            return@control
        }
        // A paused session already names the next generation, which waits for the audio.
        offerStream(live, client)
        resumeAt(client, from)
    }

    /**
     * Pauses here at once, where [heardMs] says the audio stopped when the player knows. The
     * player keeps the audio it holds, paused, for [resume] to play on from at once; the
     * server's stream ends.
     */
    fun pause(heardMs: Long? = null): Deferred<Unit> = control { shown ->
        val state = _status.value
        if (state.serverId == null || !state.wantsToPlay) return@control
        ++commands
        val at = heardMs ?: shownPosition(state)
        val holds = state.stream?.takeIf { it.hls in heard && session?.isEnded == false }
        if (holds == null) retireStream() else retireNext()
        _status.value = _status.value.copy(
            wantsToPlay = false,
            positionMs = at,
            positionAtMs = null,
            placed = place(state, at),
            phase = if (state.phase == RelayStatus.Phase.Live) RelayStatus.Phase.Paused else state.phase,
        )
        shown()
        val client = client() ?: return@control
        if (session?.isEnded == false) command(client, TracksideSpeakerPlayback("pause"), changesStream = false)
    }

    fun next(): Deferred<Unit> = move(TracksideSpeakerPlayback("next")) { it.copy(index = (it.index + 1).coerceAtMost((it.items.size - 1).coerceAtLeast(0)), positionMs = 0) }

    /** [heardMs]: where the player hears the song now, when it knows. */
    fun previous(heardMs: Long? = null): Deferred<Unit> = move(TracksideSpeakerPlayback("previous")) { state ->
        if ((heardMs ?: shownPosition(state)) > RESTARTS_AFTER_MS) state.copy(positionMs = 0) else state.copy(index = (state.index - 1).coerceAtLeast(0), positionMs = 0)
    }

    fun jump(index: Int): Deferred<Unit> = control { shown ->
        val item = _status.value.items.getOrNull(index)
        if (item == null || item.itemId.isEmpty()) return@control
        moveNow(TracksideSpeakerPlayback("jump", itemId = item.itemId), shown) { it.copy(index = index, positionMs = 0) }
    }

    /**
     * Music Assistant seeks in whole seconds, so the shown position does too, and stays where
     * the new audio starts. Paused, the seek is only here until [resume] asks for it: a seek
     * would have Music Assistant play.
     */
    fun seek(positionMs: Long): Deferred<Unit> {
        val target = positionMs.coerceAtLeast(0) / 1_000 * 1_000
        return control { shown ->
            val state = _status.value
            if (state.serverId != null && !state.wantsToPlay && state.phase != RelayStatus.Phase.Failed) {
                ++commands
                retireStream()
                _status.value = _status.value.copy(positionMs = target, positionAtMs = null, moved = ++moves, placed = place(state, target))
                shown()
                return@control
            }
            moveNow(TracksideSpeakerPlayback("seek", positionMs = target), shown) { it.copy(positionMs = target) }
        }
    }

    /**
     * A seek the player made in the audio it holds: shown at once and asked of nobody. Music
     * Assistant plays on in the same stream, so what follows plays on from there too; the next
     * resume or seek tells it where this device is.
     */
    fun seekHere(positionMs: Long): Deferred<Unit> = control { shown ->
        val state = _status.value
        if (state.serverId == null || state.stream == null) return@control
        _status.value = state.copy(placed = place(state, positionMs.coerceAtLeast(0)))
        shown()
    }

    /** The player went on from the playlist it held to [RelayStatus.next], at [atMs] in the song. */
    fun spliced(url: String, atMs: Long) {
        scope.launch(work) {
            val state = _status.value
            val next = state.next?.takeIf { it.url == url } ?: return@launch
            state.stream?.let { retired += it.hls }
            heard += next.hls
            _status.value = state.copy(stream = next, next = null, spliceAtMs = null, placed = place(state, atMs))
        }
    }

    fun setShuffle(on: Boolean): Deferred<Unit> = setting(TracksideSpeakerPatch(shuffle = on)) { it.copy(shuffle = on) }

    /** off, one or all. */
    fun setRepeat(repeat: String): Deferred<Unit> = setting(TracksideSpeakerPatch(repeat = repeat)) { it.copy(repeat = repeat) }

    /** The tier to use from now on: cellular on a metered network, when the server can send it. */
    fun preferTier(cellular: Boolean, serverSendsCellular: Boolean) {
        scope.launch(work) {
            cellularAllowed = serverSendsCellular
            val wanted = if (cellular) TracksideRelaySession.Tier.CELLULAR else TracksideRelaySession.Tier.LOSSLESS
            if (wanted == preferredTier) return@launch
            preferredTier = wanted
            tierJob?.cancel()
            // A network that changes twice in a moment (Wi-Fi dropping, coming back) changes the tier once.
            tierJob = scope.launch(work) {
                delay(TIER_SETTLE_MS)
                applyTier()
            }
        }
    }

    /** Moves what plays here to the speaker [toSpeakerId]; the phone stops. True when the server took it. */
    suspend fun transfer(toSpeakerId: String): Boolean = withContext(work) {
        val speakerId = _status.value.speakerId ?: return@withContext false
        val client = client() ?: return@withContext false
        val ok = runCatching { withContext(io) { client.transfer(speakerId, toSpeakerId) } }.onFailure { say(words(it)) }.isSuccess
        if (ok) {
            retireStream()
            _status.value = _status.value.copy(wantsToPlay = false, phase = RelayStatus.Phase.Paused)
        }
        ok
    }

    /**
     * Takes a speaker's music to this phone: a session (reused or new) for [serverId], and the
     * speaker's queue moved to it. True when the server took it.
     */
    suspend fun takeFrom(serverId: String, speakerId: String, services: Map<String, String>): Boolean = withContext(work) {
        val client = clientFor(serverId) ?: return@withContext false
        if (_status.value.serverId != null && _status.value.serverId != serverId) endQuietly()
        serviceNames = services
        retireStream()
        _status.value = RelayStatus(serverId = serverId, phase = RelayStatus.Phase.Starting, wantsToPlay = true, tier = tier(), services = services, moved = ++moves)
        try {
            val live = session?.takeIf { !it.isEnded } ?: open(client, serverId, null).session
            applySession(live, client)
            withContext(io) { client.transfer(speakerId, live.speakerId) }
            refreshSpeaker(client)
            refreshQueue(client)
            true
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            fail(words(error))
            false
        }
    }

    /** Stops and ends the session: the queue went back to playing your library natively, or you signed out. */
    fun stop(message: String? = null) {
        scope.launch(work) {
            endQuietly()
            message?.let(::say)
        }
    }

    /** The server is gone or forgot this phone: stop without asking it anything. */
    fun forget(serverId: String, message: String?) {
        scope.launch(work) {
            if (_status.value.serverId != serverId) return@launch
            reset()
            message?.let(::say)
        }
    }

    // MARK: Hearing back

    /** One server event: the relay's own, and its speaker's. Anything else is ignored. */
    suspend fun handle(serverId: String, event: TracksideEvent) {
        if (event.type != RelayEvents.RELAY && event.type !in SpeakerEvents.all) return
        withContext(work) {
            if (_status.value.serverId != serverId) return@withContext
            val client = clientFor(serverId)
            when (event.type) {
                RelayEvents.RELAY -> decode(event.data, TracksideRelaySession.serializer())?.takeIf { it.id == session?.id }?.let { applySession(it, client) }
                SpeakerEvents.ADDED, SpeakerEvents.UPDATED -> decode(event.data, TracksideSpeaker.serializer())?.takeIf { it.id == _status.value.speakerId }?.let { applySpeaker(it, client) }
                SpeakerEvents.PROGRESS -> decode(event.data, SpeakerEvents.Progress.serializer())?.takeIf { it.id == _status.value.speakerId }?.let { progress ->
                    val current = speaker ?: return@let
                    if (progress.revision < current.revision) return@let
                    applySpeaker(current.copy(playback = (current.playback ?: TracksideSpeaker.Playback()).copy(state = progress.state, positionMs = progress.positionMs, positionAt = progress.positionAt)), client, moved = false)
                }
                SpeakerEvents.QUEUE -> decode(event.data, SpeakerEvents.Queue.serializer())?.takeIf { it.id == _status.value.speakerId }?.let { if (client != null) refreshQueue(client) }
                SpeakerEvents.COMMAND -> decode(event.data, SpeakerEvents.Command.serializer())
                    ?.takeIf { it.outcome == "failed" && (it.speakerId == null || it.speakerId == _status.value.speakerId) }
                    ?.let(::commandFailed)
                SpeakerEvents.REMOVED -> decode(event.data, SpeakerEvents.Removed.serializer())?.takeIf { it.id == _status.value.speakerId }?.let {
                    session = session?.copy(state = "ended")
                    retireStream()
                    _status.value = _status.value.copy(phase = RelayStatus.Phase.Ended, wantsToPlay = false)
                }
            }
        }
    }

    /** A command the server took didn't work on its music system: said once, and a start waiting on it stops waiting. */
    private fun commandFailed(outcome: SpeakerEvents.Command) {
        val error = outcome.error
        val code = error?.code.orEmpty()
        Logs.w("Relay: command failed, $code${error?.reason?.let { " $it" }.orEmpty()}")
        val state = _status.value
        val beforeMusic = state.wantsToPlay && session?.generation == 0L
        // Before the first audio, the playlist offered can only wait for music that won't come.
        if (beforeMusic) {
            retireStream()
            _status.value = _status.value.copy(wantsToPlay = false, phase = RelayStatus.Phase.Failed)
        } else if (state.wantsToPlay && state.awaitsAudio) {
            awaiting?.cancel()
            _status.value = state.copy(wantsToPlay = false, phase = RelayStatus.Phase.Failed)
        }
        // A service radio that can't be made gives way to Tracks Radio, without a word.
        val radio = radioAsked
        if (error?.reason == "radio_unavailable" && radio != null) {
            radioAsked = null
            _radioFailed.tryEmit(radio)
            return
        }
        say(RelayWords.command(code, error?.reason, serviceNames[error?.serviceId], error?.holderName, starting = beforeMusic))
    }

    /** The app came back to the foreground, or events reconnected: what was missed isn't replayed, so read it again. */
    fun refresh() {
        scope.launch(work) {
            val id = session?.id ?: return@launch
            val client = client() ?: return@launch
            runCatching { withContext(io) { client.session(id) } }.onSuccess { applySession(it, client) }
            refreshSpeaker(client)
            refreshQueue(client)
        }
    }

    /**
     * The player couldn't load its playlist: a `404` for a generation that's over, a refused
     * media token, or no network. The session is read again and its playlist played afresh,
     * a few times, before giving up.
     */
    fun streamFailed(url: String, status: Int?) {
        scope.launch(work) {
            val stream = _status.value.stream?.takeIf { it.url == url } ?: return@launch
            // Audio held through a pause that can't load again: the resume starts afresh.
            if (!_status.value.wantsToPlay) return@launch retireStream()
            val spliceAt = _status.value.spliceAtMs
            if (spliceAt != null) {
                // The held audio failed before it gave way: the new playlist plays now, from where it starts.
                retired += stream.hls
                val state = _status.value
                _status.value = state.copy(stream = state.next, next = null, spliceAtMs = null, placed = place(state, spliceAt))
                if (state.next == null) awaitStream()
                return@launch
            }
            val client = client() ?: return@launch
            val id = session?.id ?: return@launch
            val fresh = runCatching { withContext(io) { client.session(id) } }.getOrNull()
            if (fresh != null && fresh.hls != stream.hls) {
                retired += stream.hls
                applySession(fresh, client)
                return@launch
            }
            if (fresh?.isEnded == true) return@launch applySession(fresh, client)
            Logs.w("Relay: stream failed, ${RelayWords.statusClass(status)}, attempt ${stream.attempt + 1}")
            if (stream.attempt >= MAX_ATTEMPTS) {
                retireStream()
                _status.value = _status.value.copy(wantsToPlay = false, phase = RelayStatus.Phase.Failed)
                // A playlist that never had audio: Music Assistant sent none, which says more than the status does.
                val silent = fresh != null && fresh.generation < RelayStream.generationOf(stream.hls)
                say(RelayWords.stalled(fresh?.stateValue).takeIf { silent } ?: RelayWords.stream(status))
                return@launch
            }
            if (status == null) delay(RETRY_MS * (stream.attempt + 1))
            val url2 = runCatching { withContext(io) { client.streamUrl(stream.hls, fresh = status == 401 || status == 403) } }.getOrNull() ?: return@launch
            if (_status.value.stream?.hls == stream.hls) _status.value = _status.value.copy(stream = RelayStream(url2, stream.hls, stream.attempt + 1))
        }
    }

    /** The player is playing audio from [url]: its generation has begun. */
    fun streamPlaying(url: String) {
        scope.launch(work) {
            val stream = _status.value.stream?.takeIf { it.url == url } ?: return@launch
            heard += stream.hls
            while (heard.size > 32) heard.remove(heard.first())
        }
    }

    /** The player reached the end of its playlist while meant to play on: the next generation is due. */
    fun streamEnded(url: String) {
        scope.launch(work) {
            val stream = _status.value.stream?.takeIf { it.url == url && _status.value.spliceAtMs == null } ?: return@launch
            retired += stream.hls
            _status.value = _status.value.copy(stream = null)
            if (_status.value.wantsToPlay) awaitStream()
        }
    }

    // MARK: Inside

    private fun move(playback: TracksideSpeakerPlayback, guess: (RelayStatus) -> RelayStatus): Deferred<Unit> =
        control { shown -> moveNow(playback, shown, guess) }

    /** Shows the move at once: the song it goes to and where in it, which no report from before the move undoes. */
    private suspend fun moveNow(playback: TracksideSpeakerPlayback, shown: () -> Unit, guess: (RelayStatus) -> RelayStatus) {
        val state = _status.value
        if (state.serverId == null) return
        ++commands
        retireStream()
        val guessed = guess(_status.value).copy(positionAtMs = null, moved = ++moves)
        if (guessed.index != state.index || guessed.current?.mediaId != state.current?.mediaId) leave(state) else leaving = null
        _status.value = guessed.copy(placed = place(guessed, guessed.positionMs))
        itemTimer?.cancel()
        shown()
        val client = client() ?: return
        if (session?.isEnded != false) {
            // Nothing is listening for the command: start again, and let the server's queue move.
            if (state.wantsToPlay) restart(client)
            return
        }
        command(client, playback)
    }

    private fun setting(patch: TracksideSpeakerPatch, guess: (RelayStatus) -> RelayStatus): Deferred<Unit> = control { shown ->
        // Set before a queue starts, it goes with the queue's play request.
        _status.value = guess(_status.value)
        shown()
        val speakerId = _status.value.speakerId ?: return@control
        val client = client() ?: return@control
        runCatching { withContext(io) { client.patch(speakerId, patch) } }
            .onSuccess { apply(it, client, keepsStream = true) }
            .onFailure { say(words(it)); refreshSpeaker(client) }
    }

    /** A new session for a queue the server kept, playing on from where it is here. */
    private suspend fun restart(client: RelayClient) {
        try {
            val serverId = _status.value.serverId ?: return
            applySession(open(client, serverId, null).session, client)
            resumeAt(client, placedHere(_status.value), restarts = false)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            fail(words(error, starting = true))
        }
    }

    /**
     * Has Music Assistant play on from [positionMs] in the song, this device's place in it: its
     * own runs behind what was heard here. A queue it can't seek in, or no place, plays on from
     * its own.
     */
    private suspend fun resumeAt(client: RelayClient, positionMs: Long?, restarts: Boolean = true) {
        val length = _status.value.current?.durationMs ?: 0
        if (positionMs == null || positionMs <= 0 || positionMs >= length) return command(client, TracksideSpeakerPlayback("play"))
        val speakerId = _status.value.speakerId ?: session?.speakerId ?: return
        val token = commands
        val answer = try {
            withContext(io) { client.playback(speakerId, TracksideSpeakerPlayback("seek", positionMs = positionMs)) }
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (error.isRelayEnded()) {
                session = session?.copy(state = "ended")
                _status.value = _status.value.copy(phase = RelayStatus.Phase.Ended)
                if (restarts && _status.value.wantsToPlay) restart(client)
                return
            }
            Logs.w("Relay: couldn't play on from here, ${RelayWords.describe(error)}")
            return command(client, TracksideSpeakerPlayback("play"))
        }
        if (token == commands) apply(answer, client) else answer.relay?.let { applySession(it, client) }
        if (_status.value.wantsToPlay && _status.value.awaitsAudio) awaitStream()
    }

    /** Sends a command to the relay's speaker; one that changes what's heard waits for a new playlist. */
    private suspend fun command(client: RelayClient, playback: TracksideSpeakerPlayback, changesStream: Boolean = true) {
        val speakerId = _status.value.speakerId ?: session?.speakerId ?: return
        val token = commands
        try {
            val answer = withContext(io) { client.playback(speakerId, playback) }
            if (token == commands) apply(answer, client, keepsStream = !changesStream)
            else answer.relay?.let { applySession(it, client) }
            if (changesStream && _status.value.wantsToPlay && _status.value.awaitsAudio) awaitStream()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (error.isRelayEnded()) {
                session = session?.copy(state = "ended")
                _status.value = _status.value.copy(phase = RelayStatus.Phase.Ended)
                if (_status.value.wantsToPlay) restart(client)
                return
            }
            say(words(error))
            refreshSpeaker(client)
            runCatching { withContext(io) { client.session(session?.id ?: return@withContext null) } }.getOrNull()?.let { applySession(it, client) }
        }
    }

    /** A command's answer: the server's expectation of the speaker, and for the relay, its session. */
    private suspend fun apply(answer: TracksideSpeakerCommand, client: RelayClient, keepsStream: Boolean = false) {
        answer.relay?.let { applySession(it, client) }
        applySpeaker(answer.speaker, client, moved = !keepsStream)
    }

    private suspend fun applySession(fresh: TracksideRelaySession, client: RelayClient?) {
        val old = session
        if (old != null && old.id == fresh.id && fresh.generation < old.generation && !fresh.isEnded) return
        session = fresh
        val state = _status.value
        if (fresh.isEnded) {
            val beforeMusic = state.wantsToPlay && fresh.generation == 0L
            retireStream()
            _status.value = _status.value.copy(phase = RelayStatus.Phase.Ended, wantsToPlay = false, sessionId = fresh.id, speakerId = fresh.speakerId, endedReason = fresh.endedReason)
            RelayWords.ended(fresh.endedReason, beforeMusic)?.let(::say)
            return
        }
        _status.value = state.copy(
            sessionId = fresh.id,
            speakerId = fresh.speakerId,
            tier = fresh.tier,
            latencyMs = fresh.latencyMs,
            phase = when (fresh.stateValue) {
                TracksideRelaySession.State.Playing -> RelayStatus.Phase.Live
                TracksideRelaySession.State.Paused, TracksideRelaySession.State.Ready -> if (state.wantsToPlay) RelayStatus.Phase.Starting else RelayStatus.Phase.Paused
                else -> RelayStatus.Phase.Starting
            },
        )
        if (client != null) offerStream(fresh, client)
        if (fresh.tier != tier() && client != null) applyTier()
    }

    /**
     * Plays the session's playlist, unless it's one this phone has already moved on from. While
     * the player plays on from held audio, it is the one that takes over ([RelayStatus.next]),
     * named once its audio has begun, so the player never waits on it ahead.
     */
    private suspend fun offerStream(fresh: TracksideRelaySession, client: RelayClient) {
        val hls = fresh.hls ?: return
        val state = _status.value
        if (!state.wantsToPlay || hls in retired || state.stream?.hls == hls || state.next?.hls == hls) return
        val splicing = state.spliceAtMs != null && state.stream != null
        if (splicing && !(fresh.stateValue == TracksideRelaySession.State.Playing && fresh.generation >= RelayStream.generationOf(hls))) return
        val url = runCatching { withContext(io) { client.streamUrl(hls, fresh = false) } }.getOrNull() ?: return
        val now = _status.value
        if (now.wantsToPlay && hls !in retired) {
            awaiting?.cancel()
            _status.value = if (now.spliceAtMs != null && now.stream != null) now.copy(next = RelayStream(url, hls)) else now.copy(stream = RelayStream(url, hls))
        }
    }

    /** No new playlist came with the answer: read the session a few times until one does. */
    private fun awaitStream() {
        if (awaiting?.isActive == true) return
        awaiting = scope.launch(work) {
            for (wait in AWAIT_MS) {
                delay(wait)
                val state = _status.value
                if (!state.wantsToPlay || !state.awaitsAudio) return@launch
                val id = session?.id ?: return@launch
                val client = client() ?: return@launch
                runCatching { withContext(io) { client.session(id) } }.getOrNull()?.let { applySession(it, client) }
            }
            if (_status.value.wantsToPlay && _status.value.awaitsAudio) {
                val id = session?.id
                val fresh = id?.let { client()?.let { c -> runCatching { withContext(io) { c.session(id) } }.getOrNull() } }
                Logs.w("Relay: no music after a play, session ${fresh?.state ?: "unread"} at generation ${fresh?.generation ?: "?"}")
                _status.value = _status.value.copy(wantsToPlay = false, phase = RelayStatus.Phase.Failed)
                say(RelayWords.stalled(fresh?.stateValue) ?: "Your server didn't start the music. Try again.")
            }
        }
    }

    private suspend fun applySpeaker(fresh: TracksideSpeaker, client: RelayClient?, moved: Boolean = false) {
        val old = speaker
        if (old != null && old.id == fresh.id && fresh.revision < old.revision) return
        speaker = fresh
        val playing = fresh.nowPlaying
        val state = _status.value
        val positionAt = fresh.playback?.positionAt?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() }
        val shown = state.copy(
            shuffle = fresh.playback?.shuffle ?: state.shuffle,
            repeat = fresh.playback?.repeat ?: state.repeat,
        )
        if (playing == null) {
            _status.value = shown
            return
        }
        val left = leaving
        if (left != null) {
            if (now().toEpochMilli() - left.atMs < LEAVING_MS && names(playing, left)) {
                _status.value = shown
                return
            }
            leaving = null
        }
        val index = shown.items.indexOfFirst { it.itemId.isNotEmpty() && it.itemId == playing.itemId }
            .takeIf { it >= 0 } ?: shown.items.indexOfFirst { matches(it, playing) }.takeIf { it >= 0 }
        val changed = index != null && index != shown.index
        val apply = {
            val now = _status.value
            val at = index ?: now.index
            val items = if (index == null) replaceCurrent(now.items, now.index, item(playing)) else now.items
            _status.value = now.copy(
                items = items,
                index = at.coerceIn(0, (items.size - 1).coerceAtLeast(0)),
                positionMs = fresh.playback?.positionMs ?: 0,
                positionAtMs = positionAt?.takeIf { fresh.stateValue == TracksideSpeaker.State.Playing },
                shuffle = shown.shuffle,
                repeat = shown.repeat,
            )
        }
        itemTimer?.cancel()
        val client2 = client
        val serverNow = serverNowMs()
        val latency = latency(state)
        val switchIn = if (positionAt != null && changed && !moved && state.stream != null) positionAt + latency - serverNow else 0
        if (switchIn > 0) {
            // A song gave way on its own: the new one shows when it's heard, as far behind the server as the audio is.
            _status.value = shown
            itemTimer = scope.launch(work) {
                delay(switchIn.coerceAtMost(state.latencyMs * 2))
                apply()
            }
        } else apply()
        if (index == null && client2 != null && playing.itemId != null) refreshQueue(client2)
        scheduleNextRead(client2)
    }

    /** In the background no events come: read the speaker again about when the song ends, for the notification. */
    private fun scheduleNextRead(client: RelayClient?) {
        if (client == null) return
        val state = _status.value
        val length = state.current?.durationMs ?: return
        val at = state.positionAtMs ?: return
        val serverNow = serverNowMs()
        val left = length - (state.positionMs + (serverNow - at)) + latency(state)
        if (left <= 0 || left > MAX_READ_AHEAD_MS) return
        val revision = speaker?.revision
        scope.launch(work) {
            delay(left + READ_SLACK_MS)
            if (speaker?.revision == revision && _status.value.wantsToPlay) refreshSpeaker(client)
        }
    }

    private suspend fun refreshSpeaker(client: RelayClient) {
        val id = _status.value.speakerId ?: return
        runCatching { withContext(io) { client.speaker(id) } }.getOrNull()?.let { applySpeaker(it, client, moved = true) }
    }

    private suspend fun refreshQueue(client: RelayClient) {
        val id = _status.value.speakerId ?: return
        val serverId = _status.value.serverId ?: return
        val queue = runCatching { withContext(io) { client.queue(id, QUEUE_LIMIT, QUEUE_HISTORY) } }.getOrNull() ?: return
        if (_status.value.speakerId != id) return
        val items = queue.items.map { item(serverId, it) }
        if (items.isEmpty()) return
        val reported = queue.currentIndex?.let { index -> queue.items.indexOfFirst { it.index == index } }?.takeIf { it >= 0 } ?: 0
        val left = leaving?.takeIf { now().toEpochMilli() - it.atMs < LEAVING_MS && items[reported].let { item -> item.itemId == it.itemId && it.itemId.isNotEmpty() || item.mediaId == it.mediaId } }
        // Read before the server moved on from the song a skip left: the song skipped to stays.
        val current = left?.let { _status.value.current?.mediaId }?.let { id -> items.indexOfFirst { it.mediaId == id } }?.takeIf { it >= 0 } ?: reported
        _status.value = _status.value.copy(items = items, index = current, shuffle = queue.shuffle ?: _status.value.shuffle, repeat = queue.repeat ?: _status.value.repeat)
    }

    private suspend fun applyTier() {
        val fresh = session?.takeIf { !it.isEnded } ?: return
        val wanted = tier()
        if (fresh.tier == wanted) return
        val client = client() ?: return
        val answer = try {
            withContext(io) { client.setTier(fresh.id, wanted) }
        } catch (error: CancellationException) {
            throw error
        } catch (error: TracksideError.Server) {
            // A server without an encoder stays lossless; that's never worth a word.
            if (error.capability == "relay_cellular") cellularAllowed = false
            return
        } catch (_: Exception) {
            return
        }
        // While playing, a tier change starts a new generation: this one is done.
        if (answer.hls != _status.value.stream?.hls) retireStream()
        applySession(answer, client)
    }

    private fun tier() = if (preferredTier == TracksideRelaySession.Tier.CELLULAR && cellularAllowed) TracksideRelaySession.Tier.CELLULAR else TracksideRelaySession.Tier.LOSSLESS

    private fun retireStream() {
        awaiting?.cancel()
        val state = _status.value
        listOfNotNull(state.stream, state.next).forEach(::retire)
        if (state.stream != null || state.next != null || state.spliceAtMs != null) _status.value = state.copy(stream = null, next = null, spliceAtMs = null)
    }

    /** Keeps what plays and lets go of the playlist that was to take over from it. */
    private fun retireNext() {
        val state = _status.value
        state.next?.let(::retire)
        if (state.next != null || state.spliceAtMs != null) _status.value = state.copy(next = null, spliceAtMs = null)
    }

    private fun retire(stream: RelayStream) {
        // Only a generation that had begun is over: one still waiting for its first audio is
        // where the audio for what comes next arrives, so it stays playable.
        if (stream.hls in heard || RelayStream.generationOf(stream.hls) <= (session?.generation ?: Long.MAX_VALUE)) retired += stream.hls
        while (retired.size > 32) retired.remove(retired.first())
    }

    private fun place(state: RelayStatus, positionMs: Long): RelayStatus.Placed? =
        state.current?.let { RelayStatus.Placed(it.mediaId, positionMs.coerceAtLeast(0), ++places) }

    /** Where this device put the song playing, when it did. */
    private fun placedHere(state: RelayStatus): Long? = state.placed?.takeIf { it.mediaId == state.current?.mediaId }?.positionMs

    private fun leave(state: RelayStatus) {
        leaving = state.current?.let { Leaving(it.itemId, it.mediaId, now().toEpochMilli()) }
    }

    /** Whether the server's now playing is the song [left]. */
    private fun names(playing: TracksideSpeaker.NowPlaying, left: Leaving): Boolean {
        if (left.itemId.isNotEmpty() && playing.itemId != null) return playing.itemId == left.itemId
        val serverId = _status.value.serverId ?: return false
        val id = playing.ref?.let { CatalogMedia.mediaId(serverId, it) } ?: playing.songId?.let { ServerLibrary.mediaId(serverId, it) }
        return id == left.mediaId
    }

    private suspend fun endQuietly() {
        val ending = session
        val client = client()
        reset()
        if (ending != null && !ending.isEnded && client != null) {
            scope.launch(io) { runCatching { client.end(ending.id) } }
        }
    }

    private fun endWarmed(serverId: String) {
        val ending = session ?: return
        session = null
        scope.launch(io) { runCatching { clientFor(serverId)?.end(ending.id) } }
    }

    private fun reset() {
        leaving = null
        warmedFor = null
        opening = null
        awaiting?.cancel()
        itemTimer?.cancel()
        tierJob?.cancel()
        session = null
        speaker = null
        retired.clear()
        heard.clear()
        _status.value = RelayStatus()
    }

    private fun fail(message: String) {
        retireStream()
        _status.value = _status.value.copy(wantsToPlay = false, phase = RelayStatus.Phase.Failed)
        say(message)
    }

    private fun say(message: String) {
        _messages.tryEmit(message)
    }

    /** Where the item is now as shown, by the server's clock less what's not yet heard. */
    private fun shownPosition(state: RelayStatus): Long = RelayClock.position(state, serverNowMs())

    private fun <T> decode(data: String, serializer: kotlinx.serialization.KSerializer<T>): T? =
        runCatching { TracksideJson.decodeFromString(serializer, data) }.getOrNull()

    private fun matches(item: RelayItem, playing: TracksideSpeaker.NowPlaying): Boolean {
        val serverId = _status.value.serverId ?: return false
        val id = playing.ref?.let { CatalogMedia.mediaId(serverId, it) } ?: playing.songId?.let { ServerLibrary.mediaId(serverId, it) } ?: return false
        return item.itemId.isEmpty() && item.mediaId == id
    }

    private fun replaceCurrent(items: List<RelayItem>, index: Int, item: RelayItem): List<RelayItem> =
        if (items.isEmpty()) listOf(item) else items.toMutableList().also { it[index.coerceIn(0, it.lastIndex)] = item }

    private fun item(playing: TracksideSpeaker.NowPlaying): RelayItem {
        val serverId = _status.value.serverId.orEmpty()
        return RelayItem(
            itemId = playing.itemId.orEmpty(),
            mediaId = playing.ref?.let { CatalogMedia.mediaId(serverId, it) } ?: playing.songId?.let { ServerLibrary.mediaId(serverId, it) } ?: "relay:${playing.itemId.orEmpty()}",
            title = playing.title,
            artist = playing.artist,
            album = playing.album,
            artworkId = playing.artworkId,
            durationMs = playing.durationMs,
            serviceId = playing.serviceId,
        )
    }

    private fun item(serverId: String, it: TracksideSpeakerQueue.Item) = RelayItem(
        itemId = it.itemId,
        mediaId = it.ref?.let { ref -> CatalogMedia.mediaId(serverId, ref) } ?: it.songId?.let { id -> ServerLibrary.mediaId(serverId, id) } ?: "relay:${it.itemId}",
        title = it.title,
        artist = it.artist,
        album = it.album,
        artworkId = it.artworkId,
        durationMs = it.durationMs,
        serviceId = it.serviceId,
    )

    private fun Throwable.isRelayEnded() = this is TracksideError.Server && reason == "relay_ended"

    private fun words(error: Throwable, starting: Boolean = false): String {
        Logs.w("Relay: ${RelayWords.describe(error)}")
        return RelayWords.of(error, serviceNames, starting)
    }

    companion object {
        const val RESTARTS_AFTER_MS = 3_000L
        /** A press of play this soon after a new queue was asked for came with it. */
        const val SAME_PRESS_MS = 1_000L
        const val TIER_SETTLE_MS = 2_000L
        const val MAX_ATTEMPTS = 3
        const val RETRY_MS = 1_000L
        /**
         * As long as the server gives Music Assistant to bring the first audio, with Apple
         * Music's licence and rate limits in it. Read often at first: the relay's event usually
         * names the playlist sooner, and these are for when it doesn't come.
         */
        val AWAIT_MS = listOf(500L, 500L, 1_000L, 1_500L, 2_000L, 3_000L, 4_000L, 5_000L, 5_000L, 5_000L, 3_000L)
        const val QUEUE_LIMIT = 100
        const val QUEUE_HISTORY = 20
        const val MAX_READ_AHEAD_MS = 20 * 60_000L
        const val READ_SLACK_MS = 1_500L
        const val SETTLE_READ_MS = 2_500L
        /** How long a held queue stays ready: inside the server's music system's pause timeout (30 s). */
        const val HELD_FOR_MS = 25_000L
        /** Held audio that runs this close to the song's end plays on as a fresh start instead: the next song may already be in it. */
        const val SPLICE_END_MS = 2_000L
        /** How long reports naming the song a skip left are taken as from before it. */
        const val LEAVING_MS = 10_000L
    }
}

/** Where the relay's item is, as heard. */
object RelayClock {
    /**
     * [audibleAtMs] is the program date of what plays now (the server's clock), when the
     * player knows it; otherwise the server's clock less the relay's latency stands in.
     */
    fun position(state: RelayStatus, serverNowMs: Long, audibleAtMs: Long? = null): Long {
        val at = state.positionAtMs ?: return state.positionMs.coerceAtLeast(0)
        if (!state.wantsToPlay) return state.positionMs.coerceAtLeast(0)
        val heard = audibleAtMs ?: (serverNowMs - state.latencyMs)
        val position = state.positionMs + (heard - at)
        val length = state.current?.durationMs
        return position.coerceIn(0, length?.takeIf { it > 0 } ?: Long.MAX_VALUE)
    }
}

/**
 * Where the relay's item is as heard, for the player to show. What plays here is the truth:
 * while audio plays the position runs from the playlist's program dates, forward only (but for a
 * seek in what the player holds), and the server's reports never move it. A playlist new to the
 * song starts from where this device put it ([RelayStatus.placed]: a seek, a skip, a resume),
 * else from where it was, and only when nothing here knows (a first start elsewhere, a seek on
 * another app) from where the server says. While nothing plays (paused, waiting for audio, a
 * stall) it holds still. When a song gives way to the next in the same audio, the next starts
 * where the last one's length runs out. Not thread safe: the player's thread only.
 */
class RelayPosition {
    private class Anchor(val stream: String?, val audibleAtMs: Long, val positionMs: Long)

    private var item: Pair<Int, String?>? = null
    private var length: Long? = null
    private var moved = -1L
    private var anchor: Anchor? = null
    private var shown: Long? = null
    private var placed: RelayStatus.Placed? = null
    /** Where the next playlist new to the song starts, for that playlist only when it names one. */
    private var due: Pair<String?, Long>? = null

    /**
     * [audibleAtMs]: the program date of what plays now, when the player knows it. [playing]:
     * audio is coming out now. [stream]: the playlist that audio is from.
     */
    fun position(state: RelayStatus, serverNowMs: Long, audibleAtMs: Long?, playing: Boolean, stream: String? = state.stream?.hls): Long {
        val key = state.index to state.current?.mediaId
        if (state.moved != moved) {
            moved = state.moved
            anchor = null
            shown = null
            due = null
        } else if (key.second != item?.second) {
            anchor = anchor?.let { old -> length?.let { Anchor(old.stream, old.audibleAtMs, old.positionMs - it) } }
            shown = null
            due = null
        }
        item = key
        length = state.current?.durationMs?.takeIf { it > 0 }
        val local = state.placed?.takeIf { it.mediaId == state.current?.mediaId }
        if (local != placed) {
            placed = local
            if (local != null) {
                shown = local.positionMs
                due = null to local.positionMs
            }
        }
        val max = length ?: Long.MAX_VALUE
        if (!playing) return (shown ?: state.positionMs).coerceIn(0, max)
        val heard = audibleAtMs ?: (serverNowMs - state.latencyMs)
        var carried = anchor?.takeIf { it.stream == stream }?.let { it.positionMs + (heard - it.audibleAtMs) }
        val running = anchor
        // Repeating one song, it starts over in the same audio where its length runs out.
        if (carried != null && running != null && state.repeat == "one" && carried >= max) {
            anchor = Anchor(running.stream, running.audibleAtMs, running.positionMs - max)
            carried -= max
            shown = null
        }
        val last = shown
        val position = when {
            carried == null -> {
                val base = due?.takeIf { it.first == null || it.first == stream }?.second
                    ?: if (state.positionAtMs != null) RelayClock.position(state, serverNowMs, heard) else last ?: state.positionMs
                anchor = Anchor(stream, heard, base)
                base
            }
            last != null && carried < last - JUMP_MS -> carried
            else -> maxOf(carried, last ?: carried)
        }.coerceIn(0, max)
        due = null
        shown = position
        return position
    }

    /** The playlist [stream] takes over from the one playing, at [positionMs] in the song. */
    fun continueOn(stream: String, positionMs: Long) {
        due = stream to positionMs
        shown = positionMs
    }

    /** Where in the song the audio of [stream] at program date [audibleAtMs] is, once its audio has played. */
    fun contentAt(audibleAtMs: Long, stream: String?): Long? =
        anchor?.takeIf { it.stream == stream }?.let { it.positionMs + (audibleAtMs - it.audibleAtMs) }

    /** The program date in [stream] of [positionMs] in the song, once its audio has played. */
    fun dateOf(positionMs: Long, stream: String?): Long? =
        anchor?.takeIf { it.stream == stream }?.let { it.audibleAtMs + (positionMs - it.positionMs) }

    companion object {
        /** Further back than this in the same playlist is a seek in what's held, not jitter. */
        const val JUMP_MS = 500L
    }
}

/**
 * The one line said when the relay can't play, by the reason the server gives. A reason it
 * doesn't give gets the plain line with the error's stable code, so the owner can tell what
 * happened without the logs.
 */
object RelayWords {
    /** [starting]: the error answered opening a session, where a missing route means no music services. */
    fun of(error: Throwable, services: Map<String, String> = emptyMap(), starting: Boolean = false): String = when (error) {
        is TracksideError.CatalogUnavailable, is TracksideError.SpeakersUnavailable -> "Music services aren't available right now."
        is TracksideError.RateLimited -> "One moment. Try again shortly."
        is TracksideError.Forbidden -> "This device can't play music services from your server."
        is TracksideError.Unauthenticated -> "Your server doesn't know this device anymore."
        is TracksideError.NotFound -> if (starting) NOT_SET_UP else "That isn't available anymore."
        is TracksideError.Unavailable -> when (error.code) {
            "library_unavailable" -> "That song's library is offline on your server."
            else -> "Your server is busy. Try again shortly."
        }
        is TracksideError.Server -> server(error, services)
        is TracksideError.Http -> if (error.status >= 500) "Your server had a problem playing that." else "Your server turned that down."
        is IOException, is TracksideError.Unproven -> "Couldn't reach your server."
        else -> generic(describe(error))
    }

    private fun server(error: TracksideError.Server, services: Map<String, String>): String = error.reason?.let { reason(it, services[error.serviceId], null) } ?: when {
        error.code == "unsupported" && error.capability == "relay" -> "Your server can't play music services on this device yet."
        error.code == "unsupported" && error.capability == "relay_cellular" -> "Your server can't play music services over mobile data."
        error.code == "unsupported" -> "Your server can't do that yet."
        error.code == "forbidden" -> "This device can't play music services from your server."
        error.status >= 500 -> "Your server had a problem playing that."
        else -> generic(describe(error))
    }

    /**
     * A command the server took that its music system then didn't carry out: by its reason
     * where the server gives one, else by its code. [starting]: no music has come yet, so a
     * command that ran out of time most likely waited for this device to join.
     */
    fun command(code: String, reason: String? = null, service: String? = null, holder: String? = null, starting: Boolean = false): String =
        reason?.let { reason(it, service, holder) } ?: when (code) {
            "speakers_unavailable" -> "Music services aren't available right now."
            "timed_out" -> if (starting) "Music Assistant didn't start this device in time. Your server's dashboard says why." else "Your server took too long to start that."
            "conflict" -> LOST_DEVICE
            "command_failed" -> "Your server couldn't play that."
            else -> generic("command", code, reason)
        }

    /** A reason the server gives, the service's or the relay's own, in words; null for one it doesn't name. */
    private fun reason(reason: String, service: String?, holder: String?): String? = serviceReason(reason, service, holder) ?: when (reason) {
        "relay_limit" -> "Your server is playing music services on as many devices as it can. Try again later."
        "relay_ended" -> "The music stopped on your server. Play again to carry on."
        "not_set_up" -> NOT_SET_UP
        "failed" -> "Your server couldn't play that."
        "speaker_offline" -> LOST_DEVICE
        "powered_off" -> "This device is turned off in Music Assistant."
        "now_playing" -> "That song is playing now."
        "conflict" -> "Music Assistant couldn't do that right now. Try again."
        else -> null
    }

    /** Why a service couldn't play, in words; null for a reason that isn't the service's. */
    fun serviceReason(reason: String, service: String?, holder: String?): String? = when (reason) {
        "service_signed_out" -> service?.let { "Sign in to $it again on your server." } ?: "Sign in to that service again on your server."
        "service_busy" -> when {
            service != null && holder != null -> "$service is playing on $holder."
            service != null -> "$service is playing somewhere else."
            else -> "That service is playing somewhere else."
        }
        "not_playable" -> "That song can't play from your server right now."
        "radio_unavailable" -> service?.let { "$it can't make a radio of that right now." } ?: "That radio can't start right now."
        "drm_failed" -> "That song can't play here."
        "region_unavailable" -> "That song isn't available in your country."
        "subscription_required" -> service?.let { "Your $it plan can't play that." } ?: "Your plan can't play that."
        else -> null
    }

    /**
     * Where a play stopped short when no music came: Music Assistant never took this device as
     * a player, or took the play and sent nothing. Null when the session says neither.
     */
    fun stalled(state: TracksideRelaySession.State?): String? = when (state) {
        TracksideRelaySession.State.Starting -> NOT_CONNECTED
        TracksideRelaySession.State.Ready, TracksideRelaySession.State.Paused -> "Music Assistant didn't send any music. Your server's dashboard says why."
        else -> null
    }

    /** The playlist wouldn't load: no answer at all, turned down, or the server's own fault. */
    fun stream(status: Int?): String = when {
        status == null -> "Lost the connection to your server."
        status >= 500 -> "Your server couldn't start the stream."
        else -> "Your server turned the stream down."
    }

    /** [beforeMusic]: the session ended while a play still waited for its first audio. */
    fun ended(reason: String?, beforeMusic: Boolean = false): String? = when (reason) {
        // Idle, closed and replaced are expected: playing again just starts once more.
        "assistant_unavailable" -> "Music services aren't available right now."
        "server_restart" -> "Your server restarted. Play again to carry on."
        "revoked" -> "Your server doesn't know this device anymore."
        // Before any music, a failed session is Music Assistant turning this device away.
        "failed" -> if (beforeMusic) NOT_CONNECTED else "The music stopped on your server."
        else -> null
    }

    /** For the log: the kind of status, never an address or a token. */
    fun statusClass(status: Int?): String = when {
        status == null -> "no answer"
        status >= 500 -> "HTTP $status (server error)"
        status >= 400 -> "HTTP $status (refused)"
        else -> "HTTP $status"
    }

    /** For the log: the error's stable code and reason, without its message. */
    fun describe(error: Throwable): String = when (error) {
        is TracksideError.Server -> "HTTP ${error.status} ${error.code}" + listOfNotNull(error.reason, error.capability).joinToString("") { " $it" }
        is TracksideError.Http -> "HTTP ${error.status}"
        is TracksideError.Unavailable -> "unavailable ${error.code}"
        else -> error.javaClass.simpleName
    }

    /** The plain line with a short code built only from identifier-like words, so no message, address or token can show. */
    private fun generic(vararg parts: String?): String {
        val code = parts.asSequence().filterNotNull().flatMap { it.split(' ') }.filter(CODE_WORD::matches).joinToString(" ")
        return if (code.isEmpty()) "$GENERIC." else "$GENERIC ($code)."
    }

    private const val GENERIC = "Couldn't play that right now"
    private const val NOT_SET_UP = "Music services aren't set up on your server."
    private const val NOT_CONNECTED = "Music Assistant didn't connect to this device. Your server's dashboard says why."
    private const val LOST_DEVICE = "Music Assistant lost this device. Play again to reconnect."
    private val CODE_WORD = Regex("[A-Za-z0-9_]{1,40}")
}
