package com.waiwai.openramble

import com.waiwai.openramble.model.FirstRun
import com.waiwai.openramble.model.FirstRunConditions
import com.waiwai.openramble.model.FirstRunGate
import com.waiwai.openramble.model.FirstRunStep
import com.waiwai.openramble.model.KeyboardState
import com.waiwai.openramble.model.ModelFailure
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.Trial
import com.waiwai.openramble.model.TrialState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Pure unit tests for the three-screen Android first run (`HANDOFF.md` §8).
 */
class FirstRunTest {
    private val ready = ModelPhase.Ready(File("model.gguf"))
    private val allSet = FirstRunConditions(microphoneGranted = true, model = ready)

    @Test
    fun threeStepsInOrder() {
        assertEquals(
            listOf(FirstRunStep.WELCOME, FirstRunStep.YOUR_VOICE, FirstRunStep.TRY_IT),
            FirstRunStep.entries,
        )
        assertEquals(3, FirstRunStep.count)
        assertNull(FirstRunStep.WELCOME.previous)
        assertEquals(FirstRunStep.YOUR_VOICE, FirstRunStep.WELCOME.next)
        assertEquals(FirstRunStep.TRY_IT, FirstRunStep.YOUR_VOICE.next)
        assertNull(FirstRunStep.TRY_IT.next)
        assertEquals(1, FirstRunStep.WELCOME.number)
        assertEquals(2, FirstRunStep.YOUR_VOICE.number)
        assertEquals(3, FirstRunStep.TRY_IT.number)
    }

    @Test
    fun aFreshInstallOrInProgressFirstRunIsDue() {
        assertTrue(FirstRun.isDue(completed = false, hasTakes = false))
        assertFalse(FirstRun.isDue(completed = true, hasTakes = false))
        assertFalse(FirstRun.isDue(completed = false, hasTakes = true))
        // Once first run has started, making a trial dictation does not silently end it on relaunch.
        assertTrue(FirstRun.isDue(completed = false, hasTakes = true, savedStep = FirstRunStep.TRY_IT))
        assertFalse(FirstRun.isDue(completed = true, hasTakes = true, savedStep = FirstRunStep.TRY_IT))
    }

    @Test
    fun aDownloadStoppedWhileAwayPicksUpOnReturn() {
        val stopped = ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED)
        assertTrue(FirstRun.resumesDownloadOnReturn(FirstRunStep.YOUR_VOICE, stopped))
        assertTrue(FirstRun.resumesDownloadOnReturn(FirstRunStep.TRY_IT, stopped))
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.WELCOME, stopped))
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.YOUR_VOICE, ModelPhase.Failed(ModelFailure.DAMAGED)))
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.YOUR_VOICE, ModelPhase.Absent))
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.YOUR_VOICE, ModelPhase.Downloading(1, 2)))
    }

    @Test
    fun aRelaunchResumesOnTheSavedStep() {
        assertEquals(FirstRunStep.WELCOME, FirstRunStep.first(microphoneGranted = false))
        assertEquals(FirstRunStep.YOUR_VOICE, FirstRunStep.first(microphoneGranted = true))
        assertEquals(FirstRunStep.TRY_IT, FirstRunStep.first(microphoneGranted = false, savedStep = FirstRunStep.TRY_IT))
        assertEquals(FirstRunStep.YOUR_VOICE, FirstRunStep.parse("YOUR_VOICE"))
        assertEquals(FirstRunStep.TRY_IT, FirstRunStep.parse("TRY_IT"))
        assertNull(FirstRunStep.parse("UNKNOWN"))
    }

    @Test
    fun welcomeStartsDownloadOnlyWhenAbsentOrFailed() {
        assertTrue(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Absent))
        assertTrue(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED)))
        assertFalse(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Downloading(1, 2)))
        assertFalse(FirstRunStep.WELCOME.downloadsOnContinue(ready))
        assertFalse(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Checking))
        assertFalse(FirstRunStep.YOUR_VOICE.downloadsOnContinue(ModelPhase.Absent))
    }

    @Test
    fun onlyAnActiveDictationBlocksNavigation() {
        val busy = allSet.copy(isDictationBusy = true)
        for (step in FirstRunStep.entries) {
            assertNull(FirstRunGate.deadButtonReason(step, FirstRunConditions()))
            assertTrue(FirstRunGate.canAdvance(step, FirstRunConditions()))
            assertEquals(R.string.first_run_reason_busy, FirstRunGate.deadButtonReason(step, busy))
            assertFalse(FirstRunGate.canAdvance(step, busy))
            for (target in FirstRunStep.entries) {
                assertFalse(FirstRunGate.canJump(step, target, busy))
            }
        }
        assertTrue(FirstRunGate.canJump(FirstRunStep.WELCOME, FirstRunStep.TRY_IT, allSet))
        assertTrue(FirstRunGate.canJump(FirstRunStep.TRY_IT, FirstRunStep.WELCOME, allSet))
        assertFalse(FirstRunGate.canJump(FirstRunStep.YOUR_VOICE, FirstRunStep.YOUR_VOICE, allSet))
    }

    @Test
    fun theKeyboardStateIsReadFromAndroidsOwnLists() {
        val ours = "is.waiwai.dictation.dev/com.waiwai.openramble.system.OpenRambleImeService"
        val gboard = "com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME"
        val pkg = "is.waiwai.dictation.dev"
        assertEquals(KeyboardState.OFF, KeyboardState.of(listOf(gboard), gboard, pkg))
        assertEquals(KeyboardState.ENABLED, KeyboardState.of(listOf(gboard, ours), gboard, pkg))
        assertEquals(KeyboardState.CHOSEN, KeyboardState.of(listOf(gboard, ours), ours, pkg))
        assertEquals(KeyboardState.OFF, KeyboardState.of(listOf(ours), ours, "is.waiwai.dictation"))
        assertEquals(KeyboardState.OFF, KeyboardState.of(emptyList(), null, pkg))
    }

    @Test
    fun theTryOutReadsTheFirstNewTakeOnly() {
        val old = Take(id = "old", createdAtMs = 1L, text = "Old words", state = TakeState.WRITTEN)
        val before = setOf("old")
        assertEquals(Trial(TrialState.WAITING), Trial.of(false, listOf(old), before))
        assertEquals(Trial(TrialState.LISTENING), Trial.of(true, listOf(old), before))
        val writing = Take(id = "new", createdAtMs = 2L, text = "", state = TakeState.WRITING)
        assertEquals(Trial(TrialState.WRITING), Trial.of(false, listOf(writing, old), before))
        val written = writing.copy(text = "Hello there.", state = TakeState.WRITTEN)
        val done = Trial.of(false, listOf(written, old), before)
        assertEquals(Trial(TrialState.WRITTEN, "Hello there."), done)
        assertTrue(done.succeeded)
        val silent = writing.copy(text = "", state = TakeState.SILENT)
        assertEquals(Trial(TrialState.NOTHING_HEARD), Trial.of(false, listOf(silent, old), before))
        val failed = writing.copy(text = "", state = TakeState.FAILED)
        assertEquals(Trial(TrialState.NOT_WRITTEN), Trial.of(false, listOf(failed, old), before))
    }
}
