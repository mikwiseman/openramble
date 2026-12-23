package com.waiwai.openramble

import android.view.KeyEvent
import com.waiwai.openramble.MainActivity.Companion.ACTION_START_DICTATION
import com.waiwai.openramble.MainActivity.Companion.ACTION_STOP_DICTATION
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.Shortcut
import com.waiwai.openramble.ui.screens.Screen
import com.waiwai.openramble.ui.screens.onceRecording
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What begins or answers from outside the page: the tile, the widget and a hardware keyboard. */
class ShortcutsTest {
    @Test
    fun aRecordingBegunFromOutsideIsSeen() {
        val recording = DictationUiState(isRecording = true)
        val elsewhere = listOf(
            Screen.TakeDetail("a"), Screen.Settings, Screen.Words, Screen.Devices, Screen.Guide(), Screen.Licenses,
            Screen.Language, Screen.VoiceLockTeaching(returnToSettings = true), Screen.Stats,
        )
        for (screen in elsewhere) assertEquals("$screen", Screen.Home, screen.onceRecording(recording))
        for (screen in listOf(Screen.Home, Screen.WalkMode, Screen.Walkthrough)) {
            assertEquals("$screen shows it itself", screen, screen.onceRecording(recording))
        }
        for (screen in elsewhere) {
            assertEquals("the keyboard shows its own", screen, screen.onceRecording(recording.copy(fromKeyboard = true)))
            assertEquals("nothing is recorded", screen, screen.onceRecording(DictationUiState()))
        }
    }

    @Test
    fun aPressDoesWhatWasDrawnOrNothing() {
        fun toggles(action: String?, isRecording: Boolean, modelReady: Boolean = true) =
            IncomingIntentPolicy.togglesRecording(action, isRecording, modelReady)
        assertTrue(toggles(ACTION_START_DICTATION, isRecording = false))
        assertTrue(toggles(ACTION_STOP_DICTATION, isRecording = true))
        assertFalse("a second press ends nothing", toggles(ACTION_START_DICTATION, isRecording = true))
        assertFalse("an old Stop starts nothing", toggles(ACTION_STOP_DICTATION, isRecording = false))
        assertFalse("the app opens where the model is downloaded", toggles(ACTION_START_DICTATION, false, modelReady = false))
        assertTrue("what runs can always be ended", toggles(ACTION_STOP_DICTATION, true, modelReady = false))
        assertFalse(toggles(MainActivity.ACTION_OPEN_ROUTE, isRecording = false))
        assertFalse(toggles(null, isRecording = true))
        assertTrue("a turned phone does not ask again", IncomingIntentPolicy.shouldConsumeAndClear(ACTION_STOP_DICTATION))
    }

    @Test
    fun theKeysOfAHardwareKeyboard() {
        val ctrl = KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON
        assertEquals(Shortcut.RECORD, Shortcut.of(KeyEvent.KEYCODE_N, ctrl))
        assertEquals(Shortcut.SEARCH, Shortcut.of(KeyEvent.KEYCODE_F, ctrl))
        assertEquals(Shortcut.COPY, Shortcut.of(KeyEvent.KEYCODE_C, ctrl))
        assertEquals(Shortcut.PLAY, Shortcut.of(KeyEvent.KEYCODE_SPACE, 0))
        assertEquals("Caps Lock is no modifier", Shortcut.COPY, Shortcut.of(KeyEvent.KEYCODE_C, ctrl or KeyEvent.META_CAPS_LOCK_ON))

        assertNull("a letter by itself", Shortcut.of(KeyEvent.KEYCODE_N, 0))
        assertNull("Ctrl+Space changes the keyboard's language", Shortcut.of(KeyEvent.KEYCODE_SPACE, ctrl))
        for (other in listOf(KeyEvent.META_SHIFT_ON, KeyEvent.META_ALT_ON, KeyEvent.META_META_ON)) {
            assertNull(Shortcut.of(KeyEvent.KEYCODE_N, ctrl or other))
            assertNull(Shortcut.of(KeyEvent.KEYCODE_SPACE, other))
        }
    }
}
