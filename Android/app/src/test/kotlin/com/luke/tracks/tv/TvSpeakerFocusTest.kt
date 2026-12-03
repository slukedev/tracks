package com.luke.tracks.tv

import androidx.compose.runtime.collectAsState
import androidx.activity.ComponentActivity
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import com.luke.tracks.library.trackside.TracksideSpeaker
import com.luke.tracks.playback.PlayerState
import com.luke.tracks.speakers.ServerSpeakers
import com.luke.tracks.speakers.SpeakerControls
import com.luke.tracks.speakers.SpeakerKey
import com.luke.tracks.ui.devices.DeviceSection
import com.luke.tracks.ui.devices.DevicesUi
import com.luke.tracks.ui.devices.SpeakerUi
import com.luke.tracks.ui.theme.TracksBrand
import com.luke.tracks.ui.tv.navigation.TvDestination
import com.luke.tracks.ui.tv.navigation.TvNavigator
import com.luke.tracks.ui.tv.navigation.TvScreens
import com.luke.tracks.ui.tv.navigation.TvShell
import com.luke.tracks.ui.tv.nowplaying.SongMarks
import com.luke.tracks.ui.tv.nowplaying.SpeakerPlayer
import com.luke.tracks.ui.tv.nowplaying.TvDeviceActions
import com.luke.tracks.ui.tv.nowplaying.TvNowPlayingSwitch
import com.luke.tracks.ui.tv.theme.TvTracksTheme
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Choosing a speaker in Play On, then getting around with the remote while it plays. */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w960dp-h540dp-land-television-xhdpi")
class TvSpeakerFocusTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    private val originalPlay = TvScreens.play
    private val originalNowPlaying = TvScreens.nowPlaying
    private val navigator = TvNavigator()
    private var chosen by mutableStateOf(false)
    private val local = FakePlayer(playerState(), positionMs = 30_000)

    private val actions = object : TvDeviceActions {
        override fun bringHere() { chosen = false }
        override fun castTo(key: SpeakerKey) { chosen = true }
        override fun choose(key: SpeakerKey) { chosen = true }
        override fun setVolume(key: SpeakerKey, volume: Int) = Unit
        override fun setMembers(key: SpeakerKey, memberIds: List<String>) = Unit
        override fun leaveGroup(key: SpeakerKey) = Unit
    }

    @Before fun show() {
        TvScreens.play = { DemoHome() }
        TvScreens.nowPlaying = { onClose -> Player(onClose) }
        // The player rests after quiet seconds; the clock is the test's, so it only moves when asked.
        compose.mainClock.autoAdvance = false
        compose.setContent {
            TvTracksTheme(dark = true, dynamic = false, seed = TracksBrand) {
                TvShell(navigator, MutableStateFlow(PlayerState(current = TvDemo.song, isPlaying = true)))
            }
        }
        settle()
    }

    @After fun restore() {
        TvScreens.play = originalPlay
        TvScreens.nowPlaying = originalNowPlaying
    }

    @Composable
    private fun Player(onClose: () -> Unit) {
        val state by local.state.collectAsState()
        TvNowPlayingSwitch(
            state = state,
            position = local.position,
            player = local,
            radio = null,
            marks = SongMarks(false, false),
            onLike = {},
            onHearLess = { _, _ -> },
            onClose = onClose,
            service = null,
            devices = devices(chosen),
            deviceActions = actions,
            speakerPlayer = { cast ->
                val player = remember(cast.key) { SpeakerPlayer(cast.key, {}, {}, {}, {}, { _, _ -> }, { _, _ -> }, { _, _ -> }) }
                SideEffect { player.show(cast) }
                player
            },
        )
    }

    /** Into Play On from the player, and the Kitchen picked. */
    private fun chooseKitchen() {
        compose.runOnIdle { navigator.openNowPlaying() }
        settle()
        press(Key.DirectionDown)
        repeat(8) { if (focused() != "Play On") press(Key.DirectionRight) }
        assertEquals("Play On", focused())
        press(Key.DirectionCenter)
        assertEquals("This TV", focused())
        press(Key.DirectionDown)
        assertEquals("Kitchen", focused())
        press(Key.DirectionCenter)
        assertTrue(chosen)
    }

    @Test fun choosingASpeakerKeepsFocusInPlayOn() {
        chooseKitchen()
        assertEquals("Kitchen", focused())
        // Down onto its volume, and back up.
        press(Key.DirectionDown)
        assertEquals("Quieter", focused())
        press(Key.DirectionUp)
        assertEquals("Kitchen", focused())
    }

    @Test fun backLeavesPlayOnThenThePlayerAndTheRailStillWorks() {
        chooseKitchen()
        back()
        assertEquals("Play On", focused())
        press(Key.DirectionUp)
        assertTrue("the transport has focus, not ${focused()}", focused() in setOf("Previous", "Play", "Pause", "Next"))
        back()
        assertFalse(navigator.nowPlayingOpen)
        assertEquals(TvDemo.albums[0].title, focused())
        press(Key.DirectionLeft)
        assertEquals("Play", focused())
        press(Key.DirectionDown)
        assertEquals("Library", focused())
        press(Key.DirectionCenter)
        assertEquals(TvDestination.Library, navigator.destination)
    }

    @Test fun thePlayerFollowsTheSpeakerWhenItsChosenWithPlayOnClosed() {
        compose.runOnIdle { navigator.openNowPlaying() }
        settle()
        assertEquals("Pause", focused())
        compose.runOnIdle { chosen = true }
        settle()
        assertTrue("focus stays in the player, on ${focused()}", focused() in setOf("Play", "Pause"))
        press(Key.DirectionRight)
        assertEquals("Next", focused())
        back()
        assertFalse(navigator.nowPlayingOpen)
        press(Key.DirectionLeft)
        assertEquals("Play", focused())
    }

    @Test fun anActionTheSpeakerCantDoHandsFocusToPlay() {
        compose.runOnIdle { navigator.openNowPlaying() }
        settle()
        press(Key.DirectionDown)
        repeat(8) { if (focused() != "Up Next") press(Key.DirectionRight) }
        assertEquals("Up Next", focused())
        compose.runOnIdle { chosen = true }
        settle()
        assertTrue("focus went to ${focused()}", focused() in setOf("Play", "Pause"))
    }

    private fun speaker(state: String, playing: Boolean) = TracksideSpeaker(
        id = "k1", name = "Kitchen", kind = "speaker", availability = "available",
        capabilities = listOf("play", "pause", "next_previous", "seek", "volume", "shuffle", "repeat"),
        volume = 40,
        playback = TracksideSpeaker.Playback(state = state, positionMs = 61_000),
        nowPlaying = if (playing) TracksideSpeaker.NowPlaying(title = "Saltwater", artist = "Mara Solis", album = "Glasshouse Weather", durationMs = 214_000, itemId = "q1", origin = "queue") else null,
    )

    private fun devices(chosen: Boolean): DevicesUi {
        val kitchen = SpeakerUi(
            key = SpeakerKey("home", "k1"), speaker = speaker(if (chosen) "playing" else "idle", playing = chosen), controls = SpeakerControls.of(speaker("idle", false)),
            canControl = true, connecting = false, chosen = chosen, memberNames = emptyList(), leaderName = null, artwork = null,
        )
        return DevicesUi(
            offered = true,
            sections = listOf(DeviceSection("home", null, "Home", ServerSpeakers.Status.Ok, listOf(kitchen), listOf(kitchen))),
            active = kitchen.key.takeIf { chosen },
            casting = kitchen.takeIf { chosen },
        )
    }

    private fun press(key: Key) {
        compose.onRoot().performKeyInput { pressKey(key) }
        settle()
    }

    private fun back() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        settle()
    }

    private fun settle() {
        compose.mainClock.advanceTimeBy(600)
        compose.waitForIdle()
    }

    private fun focused(): String? {
        val node = runCatching { compose.onNode(isFocused()).fetchSemanticsNode() }.getOrNull() ?: return null
        return node.config.getOrNull(SemanticsProperties.ContentDescription)?.firstOrNull()?.substringBefore(',')
            ?: node.config.getOrNull(SemanticsProperties.Text)?.firstOrNull()?.text
    }
}
