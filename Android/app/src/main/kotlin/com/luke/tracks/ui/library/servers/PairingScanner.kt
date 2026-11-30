package com.luke.tracks.ui.library.servers

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import com.luke.tracks.system.isTv
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.luke.tracks.ui.sources.openAppSettings
import com.luke.tracks.graph
import com.luke.tracks.library.CombinedLibrary
import com.luke.tracks.library.ServerAddress
import com.luke.tracks.library.trackside.PairingLinks
import com.luke.tracks.library.trackside.PairingPayload
import kotlinx.coroutines.launch

/**
 * Remembers a scanner to start from a button. It asks for the camera, then opens a full-screen
 * camera that hands over the first pairing link it reads; [onProblem] says why it couldn't.
 * Does nothing on a TV.
 */
@Composable
fun rememberPairingScanner(onLink: (String) -> Unit, onProblem: (String) -> Unit): () -> Unit {
    val context = LocalContext.current
    val link by rememberUpdatedState(onLink)
    val problem by rememberUpdatedState(onProblem)
    var scanning by rememberSaveable { mutableStateOf(false) }
    var cameraOff by remember { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val activity = context.findActivity()
        when {
            granted -> scanning = true
            // After "Don't allow" twice the system answers no without asking, so the settings page is the way.
            activity != null && !ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.CAMERA) -> cameraOff = true
            else -> problem("Scanning needs the camera. Paste the link instead.")
        }
    }

    if (scanning) {
        PairingScannerDialog(
            onLink = { scanning = false; link(it) },
            onClose = { scanning = false },
            onUnavailable = { scanning = false; problem("Can't open the camera. Paste the link instead.") },
        )
    }
    if (cameraOff) {
        AlertDialog(
            onDismissRequest = { cameraOff = false },
            title = { Text("Camera Access Is Off") },
            text = { Text("Allow Tracks to use the camera in Settings to scan pairing codes.") },
            confirmButton = { TextButton(onClick = { cameraOff = false; openAppSettings(context) }) { Text("Open Settings") } },
            dismissButton = { TextButton(onClick = { cameraOff = false }) { Text("Cancel") } },
        )
    }

    return remember(context) {
        {
            when {
                context.isTv -> Unit
                ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED -> scanning = true
                else -> permission.launch(Manifest.permission.CAMERA)
            }
        }
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

/**
 * Asks before pairing with a `trackside://pair` link opened from outside the app or scanned:
 * a link can come from anywhere, so nothing is sent until you say so.
 */
@Composable
fun PairingLinkPrompt() {
    val context = LocalContext.current
    val pending by PairingLinks.pending.collectAsStateWithLifecycle()
    val link = pending ?: return
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val payload = remember(link) { runCatching { PairingPayload.parse(link) } }
    var pairing by remember(link) { mutableStateOf(false) }
    var problem by remember(link) { mutableStateOf(payload.exceptionOrNull()?.message) }
    val servers = (context.graph.library as? CombinedLibrary)?.servers
    val name = payload.getOrNull()?.name?.takeIf { it.isNotBlank() } ?: "this server"
    // Where it would connect: the name is whatever the link says, the addresses are what count.
    val hosts = payload.getOrNull()?.urls.orEmpty().map { ServerAddress.hostPort(it.url) }.distinct()

    AlertDialog(
        onDismissRequest = { if (!pairing) PairingLinks.clear() },
        title = { Text(if (problem != null) "Can't pair" else "Pair with $name?") },
        text = { Text(problem ?: hosts.joinToString("\n")) },
        confirmButton = {
            if (problem == null && servers != null) {
                TextButton(
                    enabled = !pairing,
                    onClick = {
                        val offer = payload.getOrNull() ?: return@TextButton
                        pairing = true
                        scope.launch {
                            runCatching { servers.pair(offer) }
                                .onSuccess {
                                    haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                                    PairingLinks.clear()
                                }
                                .onFailure {
                                    haptics.performHapticFeedback(HapticFeedbackType.Reject)
                                    problem = it.message ?: "Couldn't pair. Try again."
                                }
                            pairing = false
                        }
                    },
                ) { Text(if (pairing) "Pairing…" else "Pair") }
            }
        },
        dismissButton = { TextButton(enabled = !pairing, onClick = { PairingLinks.clear() }) { Text(if (problem != null) "OK" else "Cancel") } },
    )
}
