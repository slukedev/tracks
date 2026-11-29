package com.luke.tracks.ui.tv.nowplaying

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.onStart

enum class IdleStage { Awake, Dim }

/** Now Playing keeps its controls; only the screen dims once the remote has been quiet a while. */
object NowPlayingIdle {
    const val DimAfterMs = 5 * 60_000L

    fun at(sinceInputMs: Long): IdleStage = if (sinceInputMs < DimAfterMs) IdleStage.Awake else IdleStage.Dim
}

/**
 * The player's stage, starting over at each of [touches]. Waits with the frame clock's own time,
 * so tests drive it with a fake clock. Off ([enabled] false) it stays awake: while a panel is
 * open, say.
 */
@Composable
fun rememberIdleStage(touches: Flow<Unit>, enabled: Boolean): State<IdleStage> {
    val stage = remember { mutableStateOf(IdleStage.Awake) }
    LaunchedEffect(touches, enabled) {
        stage.value = IdleStage.Awake
        if (!enabled) return@LaunchedEffect
        touches.onStart { emit(Unit) }.collectLatest {
            stage.value = IdleStage.Awake
            delay(NowPlayingIdle.DimAfterMs)
            stage.value = IdleStage.Dim
        }
    }
    return stage
}
