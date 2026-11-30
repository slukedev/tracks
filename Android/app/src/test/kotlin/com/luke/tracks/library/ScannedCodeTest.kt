package com.luke.tracks.library

import com.luke.tracks.ui.library.servers.ScannedCode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ScannedCodeTest {
    @Test fun aFrameWithNoCodesSaysNothing() {
        assertNull(ScannedCode.of(emptyList()))
        assertNull(ScannedCode.of(listOf(null, "", "  ")))
    }

    @Test fun aPairingLinkIsHandedOverTrimmed() {
        assertEquals(ScannedCode.Pairing("trackside://pair?d=abc"), ScannedCode.of(listOf(" trackside://pair?d=abc\n")))
    }

    @Test fun theSchemeIsReadWhateverItsCase() {
        assertEquals(ScannedCode.Pairing("TRACKSIDE://PAIR?d=abc"), ScannedCode.of(listOf("TRACKSIDE://PAIR?d=abc")))
    }

    @Test fun anyOtherCodeIsNotAPairingCode() {
        assertEquals(ScannedCode.Other, ScannedCode.of(listOf("https://example.com")))
        assertEquals(ScannedCode.Other, ScannedCode.of(listOf("WIFI:S:home;T:WPA;P:secret;;")))
        assertEquals(ScannedCode.Other, ScannedCode.of(listOf("trackside://link?code=Q7RM")))
    }

    @Test fun aPairingLinkWinsOverOtherCodesInTheSameFrame() {
        assertEquals(
            ScannedCode.Pairing("trackside://pair?d=abc"),
            ScannedCode.of(listOf("https://example.com", null, "trackside://pair?d=abc")),
        )
    }
}
