package com.luke.tracks.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import com.luke.tracks.ScreenshotTest
import com.luke.tracks.ui.library.servers.PairingScannerScreen
import org.junit.Test

/** The scanner's chrome, with a stand-in for the camera's picture. */
class PairingScannerScreenshots(dark: Boolean) : ScreenshotTest(dark) {
    private val stillPicture = Brush.verticalGradient(listOf(Color(0xFF5B6770), Color(0xFF2E3338), Color(0xFF1B1E21)))

    @Test fun scanner() = snap("pairing-scanner") {
        PairingScannerScreen(problem = null, hasFlash = true, torchOn = false, onTorch = {}, onClose = {}) { Box(it.background(stillPicture)) }
    }

    @Test fun torchOn() = snap("pairing-scanner-torch") {
        PairingScannerScreen(problem = null, hasFlash = true, torchOn = true, onTorch = {}, onClose = {}) { Box(it.background(stillPicture)) }
    }

    @Test fun otherCode() = snap("pairing-scanner-other-code") {
        PairingScannerScreen(problem = "That isn't a Trackside pairing code.", hasFlash = false, torchOn = false, onTorch = {}, onClose = {}) {
            Box(it.background(stillPicture))
        }
    }
}
