package com.luke.tracks.ui.library.servers

import android.util.Size
import androidx.annotation.OptIn
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.FlashlightOff
import androidx.compose.material.icons.rounded.FlashlightOn
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.FilledTonalIconToggleButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size as Area
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.mlkit.vision.barcode.BarcodeScanner
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import com.luke.tracks.net.Logs
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The full-screen camera that reads a pairing QR code. Hands over the first pairing link it
 * sees and closes; other codes get a line and scanning goes on.
 */
@Composable
fun PairingScannerDialog(onLink: (String) -> Unit, onClose: () -> Unit, onUnavailable: () -> Unit) {
    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        val view = LocalView.current
        // The chrome sits on the camera, which is dark whatever the theme.
        SideEffect {
            val window = (view.parent as? DialogWindowProvider)?.window ?: return@SideEffect
            WindowCompat.getInsetsController(window, view).isAppearanceLightStatusBars = false
        }
        val haptics = LocalHapticFeedback.current
        var problem by remember { mutableStateOf<String?>(null) }
        var hasFlash by remember { mutableStateOf(false) }
        var torchOn by rememberSaveable { mutableStateOf(false) }
        PairingScannerScreen(
            problem = problem,
            hasFlash = hasFlash,
            torchOn = torchOn,
            onTorch = { torchOn = it },
            onClose = onClose,
        ) { modifier ->
            CameraFeed(
                torchOn = torchOn,
                onFlash = { hasFlash = it },
                onCode = { code ->
                    when (code) {
                        is ScannedCode.Pairing -> {
                            haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                            onLink(code.link)
                        }
                        ScannedCode.Other -> {
                            if (problem == null) haptics.performHapticFeedback(HapticFeedbackType.Reject)
                            problem = "That isn't a Trackside pairing code."
                        }
                    }
                },
                onUnavailable = onUnavailable,
                modifier = modifier,
            )
        }
    }
}

/** The scanner's chrome over [camera]: a viewfinder, a close button, the torch and a short line. */
@Composable
internal fun PairingScannerScreen(
    problem: String?,
    hasFlash: Boolean,
    torchOn: Boolean,
    onTorch: (Boolean) -> Unit,
    onClose: () -> Unit,
    camera: @Composable (Modifier) -> Unit,
) {
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        camera(Modifier.fillMaxSize())
        Viewfinder(Modifier.fillMaxSize())
        Row(
            Modifier
                .fillMaxWidth()
                .windowInsetsPadding(WindowInsets.safeDrawing)
                .padding(16.dp),
        ) {
            FilledTonalIconButton(onClick = onClose, modifier = Modifier.size(IconButtonDefaults.mediumContainerSize())) {
                Icon(Icons.Rounded.Close, contentDescription = "Close")
            }
            Spacer(Modifier.weight(1f))
            if (hasFlash) {
                FilledTonalIconToggleButton(
                    checked = torchOn,
                    onCheckedChange = onTorch,
                    modifier = Modifier.size(IconButtonDefaults.mediumContainerSize()),
                ) {
                    Icon(
                        if (torchOn) Icons.Rounded.FlashlightOn else Icons.Rounded.FlashlightOff,
                        contentDescription = if (torchOn) "Turn Off Flashlight" else "Turn On Flashlight",
                    )
                }
            }
        }
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            shape = MaterialTheme.shapes.extraLarge,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .windowInsetsPadding(WindowInsets.safeDrawing)
                .padding(16.dp)
                .fillMaxWidth(),
        ) {
            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("Scan Pairing Code", style = MaterialTheme.typography.titleLargeEmphasized)
                val fadeIn = fadeIn(MaterialTheme.motionScheme.fastEffectsSpec())
                val fadeOut = fadeOut(MaterialTheme.motionScheme.fastEffectsSpec())
                AnimatedContent(
                    targetState = problem,
                    transitionSpec = { fadeIn togetherWith fadeOut },
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    label = "scanner line",
                ) { shown ->
                    if (shown == null) {
                        Text(
                            "Point the camera at the code on your server's dashboard.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Rounded.ErrorOutline, contentDescription = null, tint = MaterialTheme.colorScheme.error, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(shown, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error)
                        }
                    }
                }
            }
        }
    }
}

/** Dims the camera around a rounded square where the code goes. */
@Composable
private fun Viewfinder(modifier: Modifier) {
    Canvas(modifier.graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen)) {
        val side = minOf(size.width, size.height) * 0.68f
        // A little above the middle, clear of the card at the bottom.
        val topLeft = Offset((size.width - side) / 2, (size.height - side) / 2 - size.height * 0.06f)
        val corner = CornerRadius(36.dp.toPx())
        drawRect(Color.Black.copy(alpha = 0.55f))
        drawRoundRect(Color.Transparent, topLeft, Area(side, side), corner, blendMode = BlendMode.Clear)
        drawRoundRect(Color.White, topLeft, Area(side, side), corner, style = Stroke(4.dp.toPx()))
    }
}

/**
 * The back camera's picture, with every frame read for QR codes off the main thread. The
 * camera is bound only while the screen is started and is let go when this leaves.
 */
@Composable
private fun CameraFeed(
    torchOn: Boolean,
    onFlash: (Boolean) -> Unit,
    onCode: (ScannedCode) -> Unit,
    onUnavailable: () -> Unit,
    modifier: Modifier,
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val code by rememberUpdatedState(onCode)
    val flash by rememberUpdatedState(onFlash)
    val unavailable by rememberUpdatedState(onUnavailable)
    val previewView = remember(context) {
        PreviewView(context).apply {
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            scaleType = PreviewView.ScaleType.FILL_CENTER
        }
    }
    var cameras by remember { mutableStateOf<ProcessCameraProvider?>(null) }
    var camera by remember { mutableStateOf<Camera?>(null) }

    DisposableEffect(context) {
        var waiting = true
        val future = ProcessCameraProvider.getInstance(context)
        future.addListener({
            if (!waiting) return@addListener
            cameras = runCatching { future.get() }.getOrNull()
            if (cameras == null) unavailable()
        }, ContextCompat.getMainExecutor(context))
        onDispose { waiting = false }
    }

    val provider = cameras
    if (provider != null) {
        DisposableEffect(provider, lifecycleOwner) {
            val main = ContextCompat.getMainExecutor(context)
            val analysisThread = Executors.newSingleThreadExecutor()
            val scanner = runCatching {
                BarcodeScanning.getClient(BarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build())
            }.onFailure { Logs.e("Can't start the code reader", it) }.getOrNull()
            if (scanner == null) {
                analysisThread.shutdown()
                unavailable()
                return@DisposableEffect onDispose {}
            }
            var active = true
            val preview = Preview.Builder().build().also { it.surfaceProvider = previewView.surfaceProvider }
            val analysis = ImageAnalysis.Builder()
                .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                .setResolutionSelector(
                    ResolutionSelector.Builder()
                        .setResolutionStrategy(ResolutionStrategy(Size(1280, 720), ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER))
                        .build(),
                )
                .build()
            analysis.setAnalyzer(analysisThread, PairingCodeAnalyzer(scanner, main, onFailed = { if (active) unavailable() }) { if (active) code(it) })

            fun start() {
                val selector = when {
                    runCatching { provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) }.getOrDefault(false) -> CameraSelector.DEFAULT_BACK_CAMERA
                    else -> CameraSelector.DEFAULT_FRONT_CAMERA
                }
                camera = runCatching { provider.bindToLifecycle(lifecycleOwner, selector, preview, analysis) }
                    .onFailure { Logs.e("Can't open the camera", it) }.getOrNull()
                camera?.let { flash(runCatching { it.cameraInfo.hasFlashUnit() }.getOrDefault(false)) } ?: unavailable()
            }

            fun stop() {
                runCatching { provider.unbind(preview, analysis) }
                camera = null
            }

            val observer = LifecycleEventObserver { _, event ->
                when (event) {
                    Lifecycle.Event.ON_START -> start()
                    Lifecycle.Event.ON_STOP -> stop()
                    else -> Unit
                }
            }
            lifecycleOwner.lifecycle.addObserver(observer)
            onDispose {
                active = false
                lifecycleOwner.lifecycle.removeObserver(observer)
                stop()
                analysis.clearAnalyzer()
                analysisThread.shutdown()
                runCatching { scanner.close() }
            }
        }
    }

    LaunchedEffect(camera, torchOn) {
        val shown = camera ?: return@LaunchedEffect
        if (torchOn || shown.cameraInfo.hasFlashUnit()) runCatching { shown.cameraControl.enableTorch(torchOn) }
    }

    AndroidView(factory = { previewView }, modifier = modifier)
}

/**
 * Reads each frame with ML Kit and reports what it found on [main]. Once a pairing link is
 * found it reports nothing more and lets every later frame go unread.
 */
private class PairingCodeAnalyzer(
    private val scanner: BarcodeScanner,
    private val main: Executor,
    private val onFailed: () -> Unit,
    private val onCode: (ScannedCode) -> Unit,
) : ImageAnalysis.Analyzer {
    private val found = AtomicBoolean(false)

    @OptIn(ExperimentalGetImage::class)
    override fun analyze(image: ImageProxy) {
        val frame = image.image
        if (found.get() || frame == null) {
            image.close()
            return
        }
        // A throw here would end the app from the camera's own thread, so a failure closes the scanner instead.
        val reading = runCatching { scanner.process(InputImage.fromMediaImage(frame, image.imageInfo.rotationDegrees)) }.getOrElse {
            Logs.e("Can't read the camera's picture", it)
            image.close()
            if (found.compareAndSet(false, true)) main.execute(onFailed)
            return
        }
        reading
            .addOnFailureListener(main) { error ->
                Logs.e("The code reader failed", error)
                if (found.compareAndSet(false, true)) onFailed()
            }
            .addOnSuccessListener(main) { codes ->
                if (found.get()) return@addOnSuccessListener
                val code = ScannedCode.of(codes.map { it.rawValue }) ?: return@addOnSuccessListener
                if (code is ScannedCode.Pairing && !found.compareAndSet(false, true)) return@addOnSuccessListener
                onCode(code)
            }
            // Closing the frame asks CameraX for the next one; it runs wherever ML Kit finished.
            .addOnCompleteListener(Runnable::run) { image.close() }
    }
}
