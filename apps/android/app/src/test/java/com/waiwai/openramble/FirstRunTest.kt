package com.waiwai.openramble

import com.waiwai.openramble.model.FirstRun
import com.waiwai.openramble.model.FirstRunConditions
import com.waiwai.openramble.model.FirstRunDemo
import com.waiwai.openramble.model.FirstRunGate
import com.waiwai.openramble.model.FirstRunStep
import com.waiwai.openramble.model.KeyboardAction
import com.waiwai.openramble.model.KeyboardState
import com.waiwai.openramble.model.MicrophoneQuestion
import com.waiwai.openramble.model.ModelFailure
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.SetupAction
import com.waiwai.openramble.model.SetupTask
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TourTopic
import com.waiwai.openramble.model.Trial
import com.waiwai.openramble.model.TrialState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The first run's rules, held here rather than discovered on a live screen:
 * which step, which setup task, why the one button is dead, and what the demo
 * may promise in each language.
 */
class FirstRunTest {
    private val ready = ModelPhase.Ready(File("model.gguf"))

    /** Everything a finished setup has: the microphone, notifications answered, the model. */
    private val allSet = FirstRunConditions(
        microphoneGranted = true,
        notificationsNeeded = true,
        notificationsSettled = true,
        model = ready,
    )

    @Test
    fun sixStepsInOrder() {
        assertEquals(
            listOf(
                FirstRunStep.WELCOME, FirstRunStep.SETUP, FirstRunStep.TRY_IT,
                FirstRunStep.KEYBOARD, FirstRunStep.TOUR, FirstRunStep.READY,
            ),
            FirstRunStep.entries,
        )
        assertEquals(6, FirstRunStep.count)
        assertNull(FirstRunStep.WELCOME.previous)
        assertEquals(FirstRunStep.SETUP, FirstRunStep.WELCOME.next)
        assertNull(FirstRunStep.READY.next)
        assertEquals(4, FirstRunStep.KEYBOARD.number)
    }

    @Test
    fun aFreshInstallIsTheOnlyOneThatGetsTheFirstRun() {
        assertTrue(FirstRun.isDue(completed = false, hasTakes = false))
        assertFalse(FirstRun.isDue(completed = true, hasTakes = false))
        // Someone who dictated before the first run existed is not sent back through it.
        assertFalse(FirstRun.isDue(completed = false, hasTakes = true))
        // Once first run has started, a trial dictation does not silently end it on relaunch.
        assertTrue(FirstRun.isDue(completed = false, hasTakes = true, savedStep = FirstRunStep.TRY_IT))
        assertFalse(FirstRun.isDue(completed = true, hasTakes = true, savedStep = FirstRunStep.TRY_IT))
    }

    @Test
    fun aDownloadStoppedWhileAwayPicksUpOnReturn() {
        // Android freezes the app behind Settings, and the download drops.
        val stopped = ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED)
        assertTrue(FirstRun.resumesDownloadOnReturn(FirstRunStep.SETUP, stopped))
        assertTrue(FirstRun.resumesDownloadOnReturn(FirstRunStep.KEYBOARD, stopped))
        // Not before the person asked for it, and not a file that failed its check.
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.WELCOME, stopped))
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.SETUP, ModelPhase.Failed(ModelFailure.DAMAGED)))
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.SETUP, ModelPhase.Absent))
        assertFalse(FirstRun.resumesDownloadOnReturn(FirstRunStep.SETUP, ModelPhase.Downloading(1, 2)))
    }

    @Test
    fun aRelaunchMidSetupResumesAtSetupOrSavedStep() {
        assertEquals(FirstRunStep.WELCOME, FirstRunStep.first(microphoneGranted = false))
        assertEquals(FirstRunStep.SETUP, FirstRunStep.first(microphoneGranted = true))
        assertEquals(FirstRunStep.KEYBOARD, FirstRunStep.first(microphoneGranted = true, savedStep = FirstRunStep.KEYBOARD))
        assertEquals(FirstRunStep.TRY_IT, FirstRunStep.parse("TRY_IT"))
        assertNull(FirstRunStep.parse("UNKNOWN"))
    }

    @Test
    fun welcomeStartsTheDownloadOnlyWhenThereIsNone() {
        assertTrue(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Absent))
        assertTrue(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED)))
        assertFalse(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Downloading(1, 2)))
        assertFalse(FirstRunStep.WELCOME.downloadsOnContinue(ready))
        assertFalse(FirstRunStep.WELCOME.downloadsOnContinue(ModelPhase.Checking))
        assertFalse(FirstRunStep.TOUR.downloadsOnContinue(ModelPhase.Absent))
    }

    @Test
    fun setupAsksOneThingAtATimeInOrderOfDependence() {
        val none = FirstRunConditions(notificationsNeeded = true)
        assertEquals(SetupTask.MICROPHONE, SetupTask.current(none))
        val micOnly = none.copy(microphoneGranted = true)
        assertEquals(SetupTask.NOTIFICATIONS, SetupTask.current(micOnly))
        assertEquals(SetupTask.MODEL, SetupTask.current(micOnly.copy(notificationsSettled = true)))
        assertNull(SetupTask.current(allSet))
    }

    @Test
    fun notificationsAreAskedOnlyWhereAndroidAsks() {
        val older = FirstRunConditions(microphoneGranted = true, notificationsNeeded = false)
        assertEquals(SetupTask.MODEL, SetupTask.current(older))
        assertEquals(listOf(SetupTask.MICROPHONE, SetupTask.MODEL), SetupTask.shown(older))
        assertEquals(SetupTask.entries, SetupTask.shown(older.copy(notificationsNeeded = true)))
    }

    @Test
    fun theSetupButtonIsTheTaskInHand() {
        val none = FirstRunConditions(notificationsNeeded = true)
        assertEquals(SetupAction.ASK_MICROPHONE, SetupAction.current(none, microphoneRefused = false))
        assertEquals(SetupAction.OPEN_MICROPHONE_SETTINGS, SetupAction.current(none, microphoneRefused = true))
        val mic = none.copy(microphoneGranted = true)
        assertEquals(SetupAction.ASK_NOTIFICATIONS, SetupAction.current(mic, microphoneRefused = false))
        val settled = mic.copy(notificationsSettled = true)
        assertEquals(SetupAction.DOWNLOAD, SetupAction.current(settled, false))
        assertEquals(
            SetupAction.RETRY_DOWNLOAD,
            SetupAction.current(settled.copy(model = ModelPhase.Failed(ModelFailure.DAMAGED)), false),
        )
        for (moving in listOf(ModelPhase.Checking, ModelPhase.Downloading(3, 9), ModelPhase.Verifying)) {
            assertEquals(SetupAction.WAIT, SetupAction.current(settled.copy(model = moving), false))
        }
        assertEquals(SetupAction.NEXT, SetupAction.current(allSet, false))
    }

    @Test
    fun setupButtonsSayWhatTheyDo() {
        assertEquals(R.string.action_continue, SetupAction.ASK_MICROPHONE.title)
        assertEquals(R.string.action_continue, SetupAction.ASK_NOTIFICATIONS.title)
        assertEquals(R.string.action_open_settings, SetupAction.OPEN_MICROPHONE_SETTINGS.title)
        assertEquals(R.string.setup_download, SetupAction.DOWNLOAD.title)
        assertEquals(R.string.action_try_again, SetupAction.RETRY_DOWNLOAD.title)
        assertEquals(R.string.action_continue, SetupAction.WAIT.title)
        assertEquals(R.string.action_continue, SetupAction.NEXT.title)
    }

    @Test
    fun theButtonIsDeadOnlyWhileWorkIsInMotionAndSaysWhy() {
        val settled = allSet.copy(model = ModelPhase.Downloading(1, 2))
        assertEquals(R.string.first_run_reason_downloading, FirstRunGate.deadButtonReason(FirstRunStep.SETUP, settled))
        assertEquals(
            R.string.first_run_reason_checking,
            FirstRunGate.deadButtonReason(FirstRunStep.SETUP, settled.copy(model = ModelPhase.Verifying)),
        )
        assertEquals(
            R.string.notice_model_getting_ready,
            FirstRunGate.deadButtonReason(FirstRunStep.SETUP, settled.copy(model = ModelPhase.Checking)),
        )
        // Asking, downloading and retrying are always something the person can do.
        assertNull(FirstRunGate.deadButtonReason(FirstRunStep.SETUP, FirstRunConditions()))
        assertNull(FirstRunGate.deadButtonReason(FirstRunStep.SETUP, allSet.copy(model = ModelPhase.Absent)))
        assertNull(FirstRunGate.deadButtonReason(FirstRunStep.WELCOME, FirstRunConditions()))
        assertNull(FirstRunGate.deadButtonReason(FirstRunStep.TOUR, allSet))
    }

    @Test
    fun theTryOutWaitsForWordsOrASkip() {
        assertEquals(R.string.first_run_reason_try, FirstRunGate.deadButtonReason(FirstRunStep.TRY_IT, allSet))
        assertFalse(FirstRunGate.canAdvance(FirstRunStep.TRY_IT, allSet))
        assertNull(FirstRunGate.deadButtonReason(FirstRunStep.TRY_IT, allSet.copy(trialDone = true)))
        assertTrue(FirstRunGate.canAdvance(FirstRunStep.TRY_IT, allSet.copy(trialDone = true)))
        // A replay forces nothing.
        assertNull(FirstRunGate.deadButtonReason(FirstRunStep.TRY_IT, allSet.copy(isReplay = true)))
        assertTrue(FirstRunGate.canAdvance(FirstRunStep.TRY_IT, allSet.copy(isReplay = true)))
    }

    @Test
    fun aRunningDictationHoldsEveryButtonAndSaysSo() {
        val busy = allSet.copy(isDictationBusy = true, trialDone = true)
        for (step in FirstRunStep.entries) {
            assertEquals(R.string.first_run_reason_busy, FirstRunGate.deadButtonReason(step, busy))
            assertFalse(FirstRunGate.canAdvance(step, busy))
            for (target in FirstRunStep.entries) {
                assertFalse(FirstRunGate.canJump(step, target, busy.copy(isReplay = true)))
            }
        }
        assertFalse(FirstRunGate.showsSkip(FirstRunStep.TRY_IT, busy.copy(trialDone = false)))
    }

    @Test
    fun enablingTheKeyboardIsEnoughToContinueAndMaySkip() {
        assertEquals(KeyboardAction.OPEN_SETTINGS, KeyboardAction.current(KeyboardState.OFF))
        assertEquals(KeyboardAction.NEXT, KeyboardAction.current(KeyboardState.ENABLED))
        assertEquals(KeyboardAction.NEXT, KeyboardAction.current(KeyboardState.CHOSEN))
        assertEquals(R.string.action_open_settings, KeyboardAction.OPEN_SETTINGS.title)
        assertEquals(R.string.action_continue, KeyboardAction.NEXT.title)

        val off = allSet.copy(trialDone = true)
        assertFalse(FirstRunGate.canAdvance(FirstRunStep.KEYBOARD, off))
        assertTrue(FirstRunGate.showsSkip(FirstRunStep.KEYBOARD, off))
        assertTrue(FirstRunGate.canAdvance(FirstRunStep.KEYBOARD, off.copy(keyboardSkipped = true)))
        val enabled = off.copy(keyboard = KeyboardState.ENABLED)
        assertTrue(FirstRunGate.canAdvance(FirstRunStep.KEYBOARD, enabled))
        assertFalse(FirstRunGate.showsSkip(FirstRunStep.KEYBOARD, enabled))
        val chosen = off.copy(keyboard = KeyboardState.CHOSEN)
        assertTrue(FirstRunGate.canAdvance(FirstRunStep.KEYBOARD, chosen))
        assertFalse(FirstRunGate.showsSkip(FirstRunStep.KEYBOARD, chosen))
        // Its button opens Settings or continues: never dead.
        assertNull(FirstRunGate.deadButtonReason(FirstRunStep.KEYBOARD, off))
    }

    @Test
    fun theKeyboardStateIsReadFromAndroidsOwnLists() {
        val ours = "is.waiwai.dictation.dev/com.waiwai.openramble.system.OpenRambleImeService"
        val gboard = "com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME"
        val pkg = "is.waiwai.dictation.dev"
        assertEquals(KeyboardState.OFF, KeyboardState.of(listOf(gboard), gboard, pkg))
        assertEquals(KeyboardState.ENABLED, KeyboardState.of(listOf(gboard, ours), gboard, pkg))
        assertEquals(KeyboardState.CHOSEN, KeyboardState.of(listOf(gboard, ours), ours, pkg))
        // The shipping app is not the development build, and the other way round.
        assertEquals(KeyboardState.OFF, KeyboardState.of(listOf(ours), ours, "is.waiwai.dictation"))
        assertEquals(KeyboardState.OFF, KeyboardState.of(emptyList(), null, pkg))
    }

    @Test
    fun skipAppearsWhereTheStepAllowsIt() {
        val fresh = FirstRunConditions(notificationsNeeded = true)
        assertFalse(FirstRunGate.showsSkip(FirstRunStep.SETUP, fresh))
        assertTrue(FirstRunGate.showsSkip(FirstRunStep.SETUP, fresh.copy(microphoneGranted = true)))
        assertFalse(FirstRunGate.showsSkip(FirstRunStep.SETUP, allSet.copy(model = ModelPhase.Absent)))
        assertTrue(FirstRunGate.showsSkip(FirstRunStep.TRY_IT, allSet))
        assertFalse(FirstRunGate.showsSkip(FirstRunStep.TRY_IT, allSet.copy(trialDone = true)))
        assertFalse(FirstRunGate.showsSkip(FirstRunStep.TRY_IT, allSet.copy(isReplay = true)))
        for (step in listOf(FirstRunStep.WELCOME, FirstRunStep.TOUR, FirstRunStep.READY)) {
            assertFalse(FirstRunGate.showsSkip(step, allSet))
        }
    }

    @Test
    fun jumpsGoBackFreelyAndForwardOnlyOverOpenSteps() {
        val fresh = FirstRunConditions(notificationsNeeded = true)
        assertTrue(FirstRunGate.canJump(FirstRunStep.SETUP, FirstRunStep.WELCOME, fresh))
        assertFalse(FirstRunGate.canJump(FirstRunStep.WELCOME, FirstRunStep.TRY_IT, fresh))
        assertFalse(FirstRunGate.canJump(FirstRunStep.SETUP, FirstRunStep.SETUP, fresh))
        assertTrue(FirstRunGate.canJump(FirstRunStep.WELCOME, FirstRunStep.TRY_IT, allSet))
        assertFalse(FirstRunGate.canJump(FirstRunStep.WELCOME, FirstRunStep.KEYBOARD, allSet))
        val done = allSet.copy(trialDone = true, keyboard = KeyboardState.CHOSEN)
        assertTrue(FirstRunGate.canJump(FirstRunStep.WELCOME, FirstRunStep.READY, done))
        // On a replay every step is open, in both directions.
        assertTrue(FirstRunGate.canJump(FirstRunStep.WELCOME, FirstRunStep.READY, fresh.copy(isReplay = true)))
    }

    @Test
    fun setupMovesOnByItselfOnlyWhenItCompletesUnderTheirEyes() {
        assertTrue(FirstRunGate.leavesSetupByItself(FirstRunStep.SETUP, wasComplete = false, isComplete = true, isReplay = false))
        assertFalse(FirstRunGate.leavesSetupByItself(FirstRunStep.SETUP, wasComplete = false, isComplete = true, isReplay = true))
        assertFalse(FirstRunGate.leavesSetupByItself(FirstRunStep.SETUP, wasComplete = true, isComplete = true, isReplay = false))
        assertFalse(FirstRunGate.leavesSetupByItself(FirstRunStep.TRY_IT, wasComplete = false, isComplete = true, isReplay = false))
    }

    @Test
    fun theMicrophonePictureShowsTheButtonsAndroidWillShow() {
        assertEquals(MicrophoneQuestion.THREE_ANSWERS, MicrophoneQuestion.on(30))
        assertEquals(MicrophoneQuestion.THREE_ANSWERS, MicrophoneQuestion.on(36))
        assertEquals(MicrophoneQuestion.TWO_ANSWERS, MicrophoneQuestion.on(29))
        assertEquals(
            listOf(R.string.first_run_mic_while_using, R.string.first_run_mic_only_once, R.string.first_run_dont_allow),
            MicrophoneQuestion.THREE_ANSWERS.answers,
        )
        assertEquals(R.string.first_run_mic_while_using, MicrophoneQuestion.THREE_ANSWERS.choose)
        // Android's own Allow, which is not always the app's own button word.
        assertEquals(listOf(R.string.first_run_android_allow, R.string.first_run_mic_deny), MicrophoneQuestion.TWO_ANSWERS.answers)
        assertEquals(R.string.first_run_android_allow, MicrophoneQuestion.TWO_ANSWERS.choose)
    }

    @Test
    fun theDemoPromisesCleanUpOnlyInEnglishAndRussian() {
        for (tag in listOf("en", "ru")) {
            assertTrue(FirstRunDemo.cleansUp(tag))
            assertEquals(R.string.demo_spoken_clean, FirstRunDemo.spoken(tag))
            assertEquals(R.string.demo_typed_clean, FirstRunDemo.typed(tag))
            assertEquals(R.string.demo_suggestion_clean, FirstRunDemo.suggestion(tag))
            assertEquals(R.string.demo_note_clean, FirstRunDemo.note(tag))
            assertFalse(FirstRunDemo.exampleInEnglish(tag))
        }
        for (tag in listOf("de", "el", "uk", "he")) {
            assertFalse(FirstRunDemo.cleansUp(tag))
            assertEquals(R.string.demo_spoken_plain, FirstRunDemo.spoken(tag))
            assertEquals(R.string.demo_typed_plain, FirstRunDemo.typed(tag))
            assertEquals(R.string.demo_suggestion_plain, FirstRunDemo.suggestion(tag))
            assertEquals(R.string.demo_note_plain, FirstRunDemo.note(tag))
        }
    }

    @Test
    fun hebrewIsNeverPromisedOnAPhone() {
        // A Hebrew sentence being typed would promise Hebrew speech, which only
        // the Mac hears. The example stays in English; the words around it do not.
        assertTrue(FirstRunDemo.exampleInEnglish("he"))
        assertTrue(FirstRunDemo.exampleInEnglish("iw"))
        assertFalse(FirstRunDemo.exampleInEnglish("de"))
        assertEquals(R.string.first_run_tour_languages_detail, TourTopic.LANGUAGES.detail("he"))
        assertFalse("שלום" in TourTopic.greetings)
        assertEquals(22, TourTopic.greetings.size)
    }

    @Test
    fun theTourShowsEveryAndroidAbilityOnceAndWalksItselfOnce() {
        assertEquals(
            listOf(
                TourTopic.CLEAN_UP, TourTopic.KEYBOARD, TourTopic.TILE, TourTopic.WIDGET,
                TourTopic.FILES, TourTopic.HISTORY, TourTopic.WORDS, TourTopic.LANGUAGES,
            ),
            TourTopic.entries,
        )
        assertEquals(TourTopic.KEYBOARD, TourTopic.CLEAN_UP.autoNext)
        assertNull(TourTopic.LANGUAGES.autoNext)
        assertEquals(R.string.first_run_tour_clean_title, TourTopic.CLEAN_UP.title("ru"))
        assertEquals(R.string.first_run_tour_plain_title, TourTopic.CLEAN_UP.title("fr"))
        assertEquals(R.string.first_run_tour_clean_detail, TourTopic.CLEAN_UP.detail("en"))
        assertEquals(R.string.first_run_tour_plain_detail, TourTopic.CLEAN_UP.detail("he"))
        assertEquals(5_000L, TourTopic.AUTO_ADVANCE_MS)
        assertTrue(TourTopic.playsByItself(isReplay = false, touched = false, reduceMotion = false))
        assertFalse(TourTopic.playsByItself(isReplay = true, touched = false, reduceMotion = false))
        assertFalse(TourTopic.playsByItself(isReplay = false, touched = true, reduceMotion = false))
        assertFalse(TourTopic.playsByItself(isReplay = false, touched = false, reduceMotion = true))
    }

    @Test
    fun theTryOutFollowsTheTakeItMade() {
        val before = setOf("old")
        val old = Take(id = "old", state = TakeState.WRITTEN, text = "earlier words")
        assertEquals(TrialState.WAITING, Trial.of(isRecording = false, takes = listOf(old), before = before).state)
        assertEquals(TrialState.LISTENING, Trial.of(isRecording = true, takes = listOf(old), before = before).state)

        val writing = Take(id = "new", state = TakeState.WRITING)
        assertEquals(TrialState.WRITING, Trial.of(false, listOf(writing, old), before).state)

        val written = writing.copy(state = TakeState.WRITTEN, text = "Let’s meet Wednesday.")
        val outcome = Trial.of(false, listOf(written, old), before)
        assertEquals(TrialState.WRITTEN, outcome.state)
        assertEquals("Let’s meet Wednesday.", outcome.text)
        assertTrue(outcome.succeeded)

        assertEquals(TrialState.NOTHING_HEARD, Trial.of(false, listOf(writing.copy(state = TakeState.SILENT), old), before).state)
        assertEquals(TrialState.NOT_WRITTEN, Trial.of(false, listOf(writing.copy(state = TakeState.FAILED), old), before).state)
        assertFalse(Trial.of(false, listOf(writing.copy(state = TakeState.FAILED), old), before).succeeded)
    }
}
