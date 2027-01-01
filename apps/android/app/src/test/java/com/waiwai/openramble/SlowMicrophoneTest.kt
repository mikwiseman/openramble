package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeBridge
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.KeyboardField
import com.waiwai.openramble.model.MicrophoneBreak
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.VoiceLockTeachingPhase
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.CaptureEnd
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import kotlin.random.Random

/** A phone takes its time to open and close the microphone. The person does not wait, and what they ask last counts. */
class SlowMicrophoneTest {
    @get:Rule
    val tmp = TemporaryFolder()

    /** Every time it is open it hears two seconds, or [hears]. It opens and closes when the test lets it. */
    private class Microphone : AudioRecorder() {
        val opening = Gate()
        val closing = Gate()

        @Volatile
        var works = true

        @Volatile
        var hears = 2

        @Volatile
        var opened = 0

        /** What must never be asked of a recorder. */
        @Volatile
        var wrong: String? = null

        @Volatile
        var file: File? = null

        @Volatile
        override var isRecording = false

        @Volatile
        override var durationSeconds = 0.0

        @Volatile
        override var brokenOff: CaptureEnd? = null

        /** A call has it, for so long. */
        @Volatile
        override var awayMs = 0L

        override fun start(destination: File, append: Boolean, onFrame: ((FloatArray) -> Unit)?) {
            if (isRecording) wrong = "opened twice"
            opening.pass()
            check(works) { "another app has it" }
            val before = if (append) WavFile.readAsFloats(destination).size else 0
            WavFile.writePcm16(destination, ShortArray(before + hears * WavFile.SAMPLE_RATE) { 1_000 })
            file = destination
            durationSeconds = before / WavFile.SAMPLE_RATE + hears.toDouble()
            brokenOff = null
            opened++
            isRecording = true
        }

        override fun stop(): Pair<File?, Double> {
            if (!isRecording && brokenOff == null) wrong = "closed twice"
            closing.pass()
            isRecording = false
            brokenOff = null
            return file.also { file = null } to durationSeconds
        }

        fun leave() {
            brokenOff = CaptureEnd.MICROPHONE_STOPPED
            isRecording = false
        }
    }

    private class Gate {
        private val permits = Semaphore(OPEN)
        fun shut() = permits.acquire(OPEN)
        fun open() = permits.release(OPEN)

        /** Nobody waits for ever, so a test without a second thread fails instead of standing still. */
        fun pass() {
            if (permits.tryAcquire(1, LONG_MS, TimeUnit.MILLISECONDS)) permits.release()
        }
    }

    private class Engine : SpeechEngine() {
        @Volatile
        var says = "Said."

        @Volatile
        var waitsFor: CompletableDeferred<Unit>? = null
        override val isReady = true
        override suspend fun recognize(
            samples: FloatArray,
            ownerEmbedding: FloatArray?,
            fddt: FloatArray?,
            owner: Any?,
            marks: Boolean,
            fromMicrophone: Boolean,
        ): RecognizeResult {
            val words = says
            waitsFor?.await()
            return RecognizeResult("ok", words)
        }
    }

    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val microphoneThread = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val microphone = Microphone()
    private val engine = Engine()
    private val context by lazy { FakeTestContext(tmp.root) }
    private val dir get() = File(tmp.root, "files/takes")
    private val failed = Notice.Error("sentence ${R.string.notice_microphone_failed}")

    @Before
    fun loadsTheLibraryOfThisComputer() {
        val library = File("../native/target/debug").listFiles { file -> file.name.startsWith("libopenramble_android.") }
            .orEmpty().firstOrNull { it.extension == "so" || it.extension == "dylib" }
        assumeTrue("cargo build in apps/android/native first", library != null)
        System.load(library!!.absolutePath)
        // The app loads it by name, which only a phone can.
        NativeBridge::class.java.getDeclaredField("loaded").apply {
            isAccessible = true
            setBoolean(null, true)
        }
    }

    @After
    fun end() {
        scope.cancel()
        main.close()
        microphoneThread.close()
        assertNull(microphone.wrong)
    }

    private fun app(
        keep: KeepDictations = KeepDictations.FOREVER,
        copies: Boolean = false,
        onCopy: (String) -> Unit = {},
    ) = onMain {
        AppSettings(context).setKeepDictations(keep)
        AppSettings(context).setAutoCopy(copies)
        DictationController(
            context = context,
            scope = scope,
            store = TakeStore(dir),
            wordBook = WordBook(File(tmp.root, "words.json")),
            settings = AppSettings(context),
            engine = engine,
            recorder = microphone,
            microphoneThread = microphoneThread,
            text = { "sentence $it" },
            copyToClipboard = onCopy,
        ).also { it.isOnScreen = true }
    }

    private fun <T> onMain(work: () -> T): T = runBlocking { withContext(main) { work() } }

    private fun until(what: String, isSo: () -> Boolean) {
        val end = System.nanoTime() + 10_000_000_000
        while (!onMain(isSo)) {
            assertTrue("never: $what", System.nanoTime() < end)
            Thread.sleep(2)
        }
    }

    /** Everything asked until now has been answered. */
    private fun settle() {
        runBlocking { withContext(microphoneThread) {} }
        onMain { }
    }

    private fun DictationController.isDone() = !ui.value.isRecording && !ui.value.isTranscribing
    private fun DictationController.texts() = store.takes.value.map { it.text }
    private fun sounds() = dir.list().orEmpty().filter { it.endsWith(".wav") }.sorted()

    // ---- Nobody waits ---------------------------------------------------------------

    @Test
    fun thePageGoesOnWhileTheMicrophoneOpensAndCloses() {
        val app = app()
        microphone.opening.shut()
        val began = System.nanoTime()
        onMain {
            assertTrue(app.startRecording())
            assertTrue("it is seen at once", app.ui.value.isRecording)
        }
        assertFalse(microphone.isRecording)
        assertFalse("nobody is told to speak yet", app.sound.value.isOpen)
        microphone.opening.open()
        until("the time goes on") { app.sound.value.elapsedSec == 2.0 }
        assertTrue("now", app.sound.value.isOpen)

        microphone.closing.shut()
        onMain {
            app.stopAndTranscribe()
            assertFalse(app.ui.value.isRecording)
            assertTrue("its words are being written", app.ui.value.isTranscribing)
        }
        assertTrue("the page stood still", (System.nanoTime() - began) / 1_000_000 < LONG_MS)
        assertTrue(app.store.takes.value.isEmpty())
        microphone.closing.open()
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
        assertFalse(microphone.isRecording)
    }

    // ---- What was asked last --------------------------------------------------------

    @Test
    fun aRecordingEndedBeforeItOpenedIsWrittenAndClosed() {
        val app = app()
        microphone.opening.shut()
        onMain { app.startRecording(); app.stopAndTranscribe() }
        microphone.opening.open()
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
        assertFalse(microphone.isRecording)
        assertEquals(1, microphone.opened)
    }

    @Test
    fun aRecordingDiscardedBeforeItOpenedIsClosedAndCanBeUndone() {
        val app = app()
        microphone.opening.shut()
        onMain { app.startRecording(); app.discardRecording() }
        microphone.opening.open()
        until("undo is offered") { app.ui.value.notice == Notice.DiscardUndo }
        assertFalse(microphone.isRecording)
        assertTrue(app.store.takes.value.isEmpty())
        onMain { app.undoDiscard() }
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
    }

    @Test
    fun aPauseWhileItOpensClosesTheMicrophoneAndKeepsTheSound() {
        val app = app()
        microphone.opening.shut()
        onMain { app.startRecording(); app.pauseRecording() }
        assertEquals("not the time of the recording before", 0L, onMain { app.dropMomentFlag() }!!.offsetMs)
        microphone.opening.open()
        until("it is closed") { app.sound.value.elapsedSec == 2.0 }
        assertTrue(app.ui.value.paused)
        assertFalse(microphone.isRecording)
        assertEquals("Android may end the app now", 1, TakeStore(dir).takes.value.size)

        microphone.closing.shut()
        onMain { app.resumeRecording(); app.pauseRecording(); app.resumeRecording() }
        microphone.closing.open()
        until("open again") { app.sound.value.elapsedSec == 6.0 }
        assertTrue(microphone.isRecording)
        onMain { app.stopAndTranscribe() }
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
        assertEquals("all three parts", 6.0, app.store.takes.value.single().durationSec, 0.001)
        assertEquals(6 * WavFile.SAMPLE_RATE, WavFile.readAsFloats(app.store.audioFileFor(app.store.takes.value.single())!!).size)
    }

    @Test
    fun theNextRecordingWaitsUntilTheOneBeforeIsClosed() {
        val app = app()
        engine.says = "One."
        onMain { app.startRecording() }
        until("open") { microphone.isRecording }
        microphone.closing.shut()
        onMain { app.stopAndTranscribe(); app.startRecording() }
        assertTrue(app.ui.value.isRecording)
        assertEquals("the time is its own", 0L, onMain { app.dropMomentFlag() }!!.offsetMs)
        microphone.closing.open()
        until("the first is written") { app.texts() == listOf("One.") && !app.ui.value.isTranscribing }
        assertTrue("the second goes on", app.ui.value.isRecording && microphone.isRecording)

        engine.says = "Two."
        onMain { app.stopAndTranscribe() }
        until("written") { app.texts().toSet() == setOf("One.", "Two.") && app.isDone() }
        assertEquals(2, sounds().size)
        assertFalse(microphone.isRecording)
    }

    @Test
    fun aDiscardedRecordingIsGoneWhenTheNextOneIsQuickerThanTheMicrophone() {
        val app = app()
        onMain { app.startRecording() }
        until("open") { microphone.isRecording }
        microphone.closing.shut()
        onMain { app.discardRecording(); app.startRecording() }
        microphone.closing.open()
        until("the second is open") { app.sound.value.elapsedSec == 2.0 }
        assertNull("nothing is offered over the new recording", app.ui.value.notice)
        assertEquals(listOf(microphone.file!!.name), sounds())
        onMain { app.stopAndTranscribe() }
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
    }

    @Test
    fun theKeyboardThatGoesAwayWhileItOpensStillGetsItsWords() {
        val app = app(KeepDictations.NEVER)
        val field = mutableListOf<String>()
        microphone.opening.shut()
        onMain { app.startRecording(KeyboardField(null) { field += it; true }) }
        onMain { app.stopAndTranscribe() }
        microphone.opening.open()
        until("in the field") { field == listOf("Said.") && app.isDone() }
        assertFalse(microphone.isRecording)
        assertTrue(app.store.takes.value.isEmpty())
    }

    @Test
    fun aPageThatGoesAwayWithoutTheServiceEndsARecordingThatStillOpens() {
        val app = app()
        context.allowsServices = false
        microphone.opening.shut()
        onMain { app.startRecording(); app.isOnScreen = false }
        assertFalse(app.ui.value.isRecording)
        microphone.opening.open()
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
        assertFalse(microphone.isRecording)
        assertEquals(Notice.Error("sentence ${R.string.notice_microphone_stopped}"), app.ui.value.notice)
    }

    @Test
    fun aShortCallPausesTheRecordingWhichGoesOnByItself() {
        val app = app()
        onMain { app.startRecording() }
        until("open") { app.sound.value.elapsedSec == 2.0 && app.sound.value.isOpen }
        microphone.awayMs = MicrophoneBreak.LIMIT_MS - 1
        until("it is seen") { app.ui.value.paused && !app.sound.value.isOpen }
        assertTrue("the recording stays", app.ui.value.isRecording && microphone.isRecording)
        assertNull("nothing is said", app.ui.value.notice)

        onMain { app.resumeRecording(); app.pauseRecording() }
        assertEquals("nobody can take it from a call", failed, app.ui.value.notice)
        assertTrue(app.ui.value.paused && microphone.isRecording)

        microphone.awayMs = 0L
        until("it goes on") { !app.ui.value.paused && app.sound.value.isOpen }
        onMain { app.stopAndTranscribe() }
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
        assertEquals("it was never closed", 1, microphone.opened)
        assertEquals(1, sounds().size)
    }

    @Test
    fun aLongCallEndsTheRecordingAndSaysSo() {
        val app = app()
        onMain { app.startRecording() }
        until("open") { app.sound.value.elapsedSec == 2.0 }
        microphone.awayMs = 1L
        until("it waits") { app.ui.value.paused }
        microphone.awayMs = MicrophoneBreak.LIMIT_MS
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
        assertEquals(Notice.Error("sentence ${R.string.notice_microphone_stopped}"), app.ui.value.notice)
        microphone.awayMs = 0L
        settle()
        assertFalse("it does not listen again after the call", app.ui.value.isRecording || app.ui.value.paused || microphone.isRecording)
    }

    @Test
    fun aPausedRecordingCanBeEndedOrDiscardedDuringACall() {
        val app = app()
        for (end in listOf(DictationController::stopAndTranscribe, DictationController::discardRecording)) {
            onMain { app.startRecording() }
            until("open") { app.sound.value.isOpen }
            microphone.awayMs = 1L
            until("it waits") { app.ui.value.paused }
            onMain { end(app) }
            until("it is over") { app.isDone() && !app.ui.value.paused }
            microphone.awayMs = 0L
        }
        settle()
        assertEquals(listOf("Said."), app.texts())
        assertEquals(Notice.DiscardUndo, app.ui.value.notice)
        assertFalse(microphone.isRecording)
    }

    @Test
    fun aRecordingBegunDuringACallDoesNotWaitForItsEnd() {
        val app = app()
        microphone.hears = 0
        microphone.awayMs = 1L
        onMain { app.startRecording() }
        until("it is said") { app.ui.value.notice == failed && app.isDone() }
        assertTrue(app.store.takes.value.isEmpty() && sounds().isEmpty())
    }

    @Test
    fun aMicrophoneThatIsGoneEndsTheRecordingAndSaysSo() {
        val app = app()
        onMain { app.startRecording() }
        until("open") { app.sound.value.elapsedSec == 2.0 }
        microphone.leave()
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
        assertEquals(Notice.Error("sentence ${R.string.notice_microphone_stopped}"), app.ui.value.notice)
    }

    /** Asks for anything in any order, sometimes faster than it is answered. Returns how many recordings were ended. */
    private fun askForAnything(app: DictationController, chance: Random, comesAndGoes: Boolean): Int {
        var ended = 0
        repeat(400) { step ->
            if (comesAndGoes) microphone.works = chance.nextInt(3) > 0
            onMain {
                val before = app.ui.value
                when (chance.nextInt(6)) {
                    0, 1 -> app.startRecording()
                    2 -> app.stopAndTranscribe().also { if (before.isRecording) ended++ }
                    3 -> app.pauseRecording()
                    4 -> app.resumeRecording()
                    else -> if (chance.nextInt(3) == 0) app.discardRecording()
                }
            }
            if (chance.nextInt(4) == 0) Thread.sleep(chance.nextLong(6))
            if (step % 10 == 0) {
                settle()
                val ui = onMain { app.ui.value }
                assertEquals("step $step", ui.isRecording && !ui.paused, microphone.isRecording)
                assertNull(microphone.wrong)
            }
        }
        onMain { if (app.ui.value.isRecording) app.stopAndTranscribe().also { ended++ } }
        until("all are written") { app.isDone() && app.texts().all { it == "Said." } }
        assertFalse(microphone.isRecording)
        return ended
    }

    @Test
    fun whateverIsAskedAndHoweverFastNothingIsLostAndNothingStaysOpen() {
        val app = app()
        val ended = askForAnything(app, Random(20261223), comesAndGoes = false)
        assertTrue("$ended", ended > 30)
        assertEquals(ended, app.store.takes.value.size)
    }

    @Test
    fun aMicrophoneThatComesAndGoesStaysWithWhatIsShown() {
        val app = app()
        askForAnything(app, Random(20261224), comesAndGoes = true)
        assertTrue(app.store.takes.value.all { app.store.audioFileFor(it)?.exists() == true })
        assertFalse(app.store.takes.value.isEmpty())
    }

    // ---- When it does not open ------------------------------------------------------

    @Test
    fun aMicrophoneThatDoesNotOpenIsSaidAndTakesNothingAway() {
        val app = app(KeepDictations.NEVER)
        onMain { app.startRecording() }
        onMain { app.stopAndTranscribe() }
        until("on the page") { app.ui.value.stageResult?.text == "Said." && app.isDone() }

        microphone.works = false
        for (then in listOf<DictationController.() -> Unit>(
            {},
            { stopAndTranscribe() },
            { discardRecording() },
            { pauseRecording() },
            { pauseRecording(); resumeRecording() },
            { pauseRecording(); stopAndTranscribe() },
        )) {
            onMain { app.clearNotice() }
            microphone.opening.shut()
            onMain { app.startRecording(); app.then() }
            microphone.opening.open()
            until("it is said") { app.ui.value.notice == failed && app.isDone() }
            settle()
            assertEquals(failed, app.ui.value.notice)
            assertTrue(app.isDone() && !app.ui.value.paused)
            assertEquals("the only copy of these words", "Said.", app.ui.value.stageResult?.text)
            assertTrue(sounds().isEmpty())
        }
        microphone.works = true
        onMain { app.startRecording() }
        until("the next one opens") { app.sound.value.elapsedSec == 2.0 }
    }

    @Test
    fun aRecordingThatCannotGoOnIsPausedStill() {
        val app = app()
        onMain { app.startRecording(); app.pauseRecording() }
        settle()
        microphone.works = false
        onMain { app.resumeRecording() }
        until("it is said") { app.ui.value.notice == failed }
        assertTrue(app.ui.value.isRecording && app.ui.value.paused)

        onMain { app.resumeRecording(); app.stopAndTranscribe() }
        until("what was heard is written") { app.texts() == listOf("Said.") && app.isDone() }
        assertEquals(2.0, app.store.takes.value.single().durationSec, 0.001)
    }

    /** With "Never" the page has the only copy, and it can come while a recording opens that nobody wants any more. */
    @Test
    fun wordsThatComeWhileADiscardedRecordingOpensStayOnThePage() {
        val app = app(KeepDictations.NEVER)
        engine.waitsFor = CompletableDeferred()
        onMain { app.startRecording(); app.stopAndTranscribe() }
        until("it is being written") { app.store.takes.value.size == 1 }
        microphone.opening.shut()
        onMain { app.startRecording(); app.discardRecording() }
        engine.waitsFor!!.complete(Unit)
        until("on the page") { app.ui.value.stageResult?.text == "Said." }
        microphone.opening.open()
        until("discarded") { app.ui.value.notice == Notice.DiscardUndo }
        assertEquals("Said.", app.ui.value.stageResult?.text)
    }

    @Test
    fun closingTheAppClearsWordsWaitingOnTheStage() {
        val app = app(KeepDictations.NEVER)
        onMain { app.startRecording(); app.stopAndTranscribe() }
        until("on the page") { app.ui.value.stageResult?.text == "Said." }
        onMain { app.onClosed() }
        assertNull(app.ui.value.stageResult)
    }

    @Test
    fun clearAllWhileMicrophoneClosesStillDeliversWithoutKeeping() {
        for (copies in listOf(true, false)) {
            val copied = mutableListOf<String>()
            val app = app(KeepDictations.FOREVER, copies = copies, onCopy = { copied += it })
            onMain { app.startRecording() }
            until("open") { microphone.isRecording }
            microphone.closing.shut()
            onMain { app.stopAndTranscribe(); app.clearAllTakes() }
            microphone.closing.open()
            until("done") { app.isDone() }
            settle()

            if (copies) {
                assertEquals(listOf("Said."), copied)
                assertNull(app.ui.value.stageResult)
            } else {
                assertEquals(emptyList<String>(), copied)
                val waiting = app.ui.value.stageResult
                assertEquals("Said.", waiting?.text)
                assertNull(waiting?.audioFileName)
                onMain { app.copyTake(waiting!!) }
                assertEquals(listOf("Said."), copied)
                assertNull(app.ui.value.stageResult)
                assertNull(app.ui.value.lastCopiedTakeId)
            }
            assertTrue(app.store.takes.value.isEmpty())
            assertTrue(sounds().isEmpty())
            assertTrue(TakeStore(dir).takes.value.isEmpty())
        }
    }

    @Test
    fun clearAllWhileDiscardedMicrophoneClosesPreventsUndoAndCrashRecovery() {
        val app = app(KeepDictations.FOREVER)
        val olderId = UUID.randomUUID().toString()
        val olderWav = File(dir.apply { mkdirs() }, "$olderId.wav")
        WavFile.writePcm16(olderWav, ShortArray(2 * WavFile.SAMPLE_RATE) { 1_000 })
        onMain {
            app.store.add(Take(id = olderId, audioFileName = olderWav.name, durationSec = 2.0, text = "Older.", state = TakeState.WRITTEN))
            app.startRecording()
        }
        until("open") { microphone.isRecording }
        microphone.closing.shut()
        onMain {
            app.discardRecording()
            app.clearAllTakes()
        }

        // Crash while the discarded microphone is still closing must not recover its recording.
        val crashCopy = File(tmp.root, "discard-crash").also { dir.copyRecursively(it) }
        val recovered = TakeStore(crashCopy)
        recovered.recoverUnlisted()
        assertTrue("discarded audio must be marked for crash cleanup", recovered.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), crashCopy.list()!!.toList())

        microphone.closing.open()
        settle()
        until("done") { app.isDone() }
        assertNull("late close after Delete all must not offer Undo", app.ui.value.notice)
        onMain { app.undoDiscard() }
        settle()
        assertTrue(app.store.takes.value.isEmpty())
        assertTrue(sounds().isEmpty())
        assertTrue(TakeStore(dir).takes.value.isEmpty())
    }

    // ---- The voice that is taught ---------------------------------------------------

    @Test
    fun aDictationTakesTheMicrophoneFromALessonThatStillOpens() {
        val app = app()
        microphone.opening.shut()
        onMain { app.startVoiceLockTeaching() }
        onMain { app.startRecording() }
        microphone.opening.open()
        until("the dictation is open") { app.sound.value.elapsedSec == 2.0 }
        settle()
        assertTrue(microphone.isRecording)
        assertTrue(microphone.file!!.parentFile!!.name == "takes")
        assertTrue("nothing of the lesson is left", context.cacheDir.list().orEmpty().none { it.endsWith(".wav") })
        onMain { app.stopAndTranscribe() }
        until("written") { app.texts() == listOf("Said.") && app.isDone() }
    }

    @Test
    fun aLessonWhosePageIsClosedWhileItOpensDoesNotListen() {
        val app = app()
        microphone.opening.shut()
        onMain { app.startVoiceLockTeaching() }
        onMain { app.resetVoiceLockTeachingUI() }
        microphone.opening.open()
        settle()
        settle()
        assertFalse(microphone.isRecording)
        assertEquals(VoiceLockTeachingPhase.IDLE, app.teachingState.value.phase)
        assertNull(app.teachingState.value.feedback)

        onMain { app.startVoiceLockTeaching() }
        until("the next one listens") { app.teachingState.value.phase == VoiceLockTeachingPhase.LISTENING }
        assertTrue(microphone.isRecording)
        onMain { app.stopVoiceLockTeaching() }
        settle()
        assertFalse(microphone.isRecording)
    }

    @Test
    fun aLessonStopsWhenTheAppLeavesTheScreen() {
        val app = app()
        onMain { app.startVoiceLockTeaching() }
        until("the lesson listens") { app.teachingState.value.phase == VoiceLockTeachingPhase.LISTENING }
        assertTrue(microphone.isRecording)
        onMain { app.isOnScreen = false }
        settle()
        assertFalse(microphone.isRecording)
        assertEquals(VoiceLockTeachingPhase.IDLE, app.teachingState.value.phase)
    }

    private companion object {
        const val OPEN = 1_000
        const val LONG_MS = 3_000L
    }
}
