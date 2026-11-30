package com.luke.tracks.system

import android.app.UiModeManager
import android.content.Context
import com.luke.tracks.data.ThemeChoice

/**
 * Tells Android which mode the app draws in, so the window, the splash screen and every
 * transition behind Compose match Settings instead of flashing the system's mode first.
 * Android keeps it across launches.
 */
fun Context.applyThemeChoice(choice: ThemeChoice) {
    val modes = getSystemService(UiModeManager::class.java) ?: return
    val mode = when (choice) {
        ThemeChoice.System -> UiModeManager.MODE_NIGHT_AUTO
        ThemeChoice.Light -> UiModeManager.MODE_NIGHT_NO
        ThemeChoice.Dark -> UiModeManager.MODE_NIGHT_YES
    }
    modes.setApplicationNightMode(mode)
}
