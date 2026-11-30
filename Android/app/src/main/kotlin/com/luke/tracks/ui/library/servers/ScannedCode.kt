package com.luke.tracks.ui.library.servers

import com.luke.tracks.library.trackside.PairingPayload

/** What the QR codes in one camera frame say about pairing. */
sealed interface ScannedCode {
    /** A `trackside://pair` link, ready to pair with. */
    data class Pairing(val link: String) : ScannedCode

    /** A QR code that isn't a pairing link. */
    data object Other : ScannedCode

    companion object {
        /** The first pairing link among a frame's codes, [Other] if none is one, or null for a frame with no codes. */
        fun of(values: List<String?>): ScannedCode? {
            val texts = values.mapNotNull { value -> value?.trim()?.takeIf { it.isNotEmpty() } }
            if (texts.isEmpty()) return null
            return texts.firstOrNull(PairingPayload::isLink)?.let(::Pairing) ?: Other
        }
    }
}
