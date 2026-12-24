package com.waiwai.openramble

import com.waiwai.openramble.engine.EngineWork
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.KeyboardField
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.VoiceLockGate
import com.waiwai.openramble.model.VoiceLockProfile
import com.waiwai.openramble.model.VoiceLockProfileStore
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.CaptureEnd
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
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
import java.util.concurrent.atomic.AtomicInteger

/** However a recording ends, its words reach the person: in the field they were for, or in the app. */
class WordsArriveTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private class Microphone : AudioRecorder() {
        private var file: File? = null
        override var isRecording = false
        @Volatile
        override var durationSeconds = 2.0
        override var brokenOff: CaptureEnd? = null

        override fun start(destination: File, append: Boolean, onFrame: ((FloatArray) -> Unit)?) {
            WavFile.writePcm16(destination, ShortArray(2 * WavFile.SAMPLE_RATE) { 1_000 })
            file = destination
            brokenOff = null
            isRecording = true
        }

        override fun stop(): Pair<File?, Double> {
            isRecording = false
            return file to durationSeconds
        }

        /** Someone calls. */
        fun leave() {
            brokenOff = CaptureEnd.MICROPHONE_STOPPED
            isRecording = false
        }
    }

    private class Engine : SpeechEngine() {
        var says = "Said before the call."
        var waitsFor: CompletableDeferred<Unit>? = null
        var runs = 0
        var loudest = 0f
        val microphoneRuns = mutableListOf<Boolean>()
        val cuts = mutableListOf<Pair<Boolean, Boolean>>()
        override val isReady = true
        override suspend fun recognize(
            samples: FloatArray,
            ownerEmbedding: FloatArray?,
            fddt: FloatArray?,
            owner: Any?,
            marks: Boolean,
            fromMicrophone: Boolean,
        ): RecognizeResult {
            microphoneRuns += fromMicrophone
            if (owner is EngineWork) cuts.add(owner.cutBefore to owner.cutAfter)
            runs++
            loudest = samples.max()
            waitsFor?.await()
            return RecognizeResult("ok", says)
        }
    }

    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val microphone = Microphone()
    private val engine = Engine()
    private val context by lazy { FakeTestContext(tmp.root) }
    private val dir get() = File(tmp.root, "files/takes")

    @Before
    fun loadsTheLibraryOfThisComputer() {
        val library = File("../native/target/debug").listFiles { file -> file.name.startsWith("libopenramble_android.") }
            .orEmpty().firstOrNull { it.extension == "so" || it.extension == "dylib" }
        assumeTrue("cargo build in apps/android/native first", library != null)
        System.load(library!!.absolutePath)
        // The app loads it by name, which only a phone can.
        Class.forName("com.waiwai.openramble.engine.NativeBridge").getDeclaredField("loaded").apply {
            isAccessible = true
            setBoolean(null, true)
        }
    }

    @After
    fun end() {
        scope.cancel()
        main.close()
    }

    /** The app, as it starts with what is on the disk. */
    private fun app(
        keep: KeepDictations = KeepDictations.NEVER,
        onScreen: Boolean = true,
        copies: Boolean = false,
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
            text = { "sentence $it" },
        ).also {
            it.isOnScreen = onScreen
            it.writeWhatWasCutOff()
        }
    }

    private fun sentence(id: Int) = Notice.Message("sentence $id")

    /** From now on Voice Lock knows a voice, and it is not the one that speaks. */
    private fun lockToAnotherVoice() {
        val voice = VoiceLockProfile(
            embedding = List(VoiceLockGate.EMBEDDING_DIMENSION) { if (it == 0) 1f else 0f },
            enrolledSeconds = 12.0,
            sampleCount = 3,
            enrolledDeviceUID = null,
            updatedAt = "2026-12-22T00:00:00Z",
        )
        VoiceLockProfileStore(File(context.filesDir, "voice-lock-profile.json")).save(mapOf("" to voice))
        AppSettings(context).setVoiceLockEnabled(true)
    }

    private fun DictationController.dictate() = onMain { startRecording(); stopAndTranscribe() }

    private fun <T> onMain(work: () -> T): T = runBlocking { withContext(main) { work() } }

    private fun until(what: String, isSo: () -> Boolean) {
        val end = System.nanoTime() + 10_000_000_000
        while (!onMain(isSo)) {
            assertTrue("never: $what", System.nanoTime() < end)
            Thread.sleep(5)
        }
    }

    private fun DictationController.isDone() = !ui.value.isRecording && !ui.value.isTranscribing
    private fun DictationController.texts() = store.takes.value.map { it.text }

    private fun cutOff(): String = UUID.randomUUID().toString().also {
        dir.mkdirs()
        WavFile.writePcm16(File(dir, "$it.wav"), ShortArray(2 * WavFile.SAMPLE_RATE) { 1_000 })
    }

    @Test
    fun wordsAndroidCutOffAreWrittenAndStayUntilTheyAreRead() {
        val id = cutOff()
        val first = app()
        until("the words are there") { first.store.take(id)?.hasWords == true }
        assertEquals("Said before the call.", first.store.take(id)!!.text)

        // The tile, the widget and the keyboard begin a recording without showing the list.
        onMain { first.startRecording(); first.discardRecording() }
        assertTrue(first.store.take(id)!!.hasWords)

        val next = app()
        assertEquals("they were not read yet", listOf("Said before the call."), next.texts())
        onMain { next.closeTakePage(id) }
        assertNull(next.store.take(id))
        assertFalse(File(dir, "$id.wav").exists())
    }

    @Test
    fun aRecordingThatEndsTheAppIsNotTriedAtEveryStart() {
        val id = cutOff()
        engine.waitsFor = CompletableDeferred()
        app()
        until("it is being written") { engine.runs == 1 }

        // Android ends the app there.
        engine.waitsFor = null
        val next = app()
        Thread.sleep(200)
        assertEquals(1, engine.runs)
        assertEquals("the person can still try", TakeState.FAILED, next.store.take(id)?.state)
    }

    @Test
    fun aCallEndsTheRecordingAndTheWordsStillReachTheField() {
        val app = app()
        val field = mutableListOf<String>()
        onMain { app.startRecording(KeyboardField("com.example.chat") { field += it; true }) }
        microphone.leave()
        until("the words are in the field") { field.isNotEmpty() && app.isDone() }
        assertEquals(listOf("Said before the call."), field)
        assertTrue("with Never they are nowhere else", app.store.takes.value.isEmpty())
    }

    @Test
    fun wordsWhoseFieldIsGoneWaitInTheApp() {
        val app = app()
        for (said in listOf("One.", "Two.")) {
            engine.says = said
            onMain { app.startRecording(KeyboardField("com.example.chat") { false }); app.stopAndTranscribe() }
            until("written") { said in app.texts() && app.isDone() }
        }
        assertEquals(setOf("One.", "Two."), app.texts().toSet())
        assertNull("the list shows them both", app.ui.value.stageResult)
        assertEquals(setOf("One.", "Two."), app().texts().toSet())
    }

    @Test
    fun wordsInTheFieldStayInHistoryWhenThereIsOne() {
        val app = app(KeepDictations.FOREVER)
        onMain { app.startRecording(KeyboardField(null) { true }); app.stopAndTranscribe() }
        until("written") { app.texts() == listOf("Said before the call.") && app.isDone() }
        assertFalse(app.store.takes.value.single().unseen)
    }

    @Test
    fun aPartJoinsWhatWasCorrectedMeanwhile() {
        val app = app(KeepDictations.FOREVER)
        val sound = cutOff()
        onMain { app.store.add(Take(id = sound, audioFileName = "$sound.wav", durationSec = 2.0, text = "Frist", state = TakeState.WRITTEN)) }
        engine.waitsFor = CompletableDeferred()
        engine.says = "Second."
        onMain { app.startContinuation(sound); app.stopAndTranscribe() }
        until("the engine works") { engine.runs > 0 }
        onMain { app.store.update(sound) { it.withText("First.") } }
        engine.waitsFor!!.complete(Unit)
        until("joined") { app.store.take(sound)!!.segmentCount == 2 && app.isDone() }

        val joined = app.store.takes.value.single()
        assertEquals("First.\n\nSecond.", joined.text)
        assertEquals((4.4 * WavFile.SAMPLE_RATE).toInt(), WavFile.readAsFloats(app.store.audioFileFor(joined)!!).size)
    }

    // ---- Written once more ----------------------------------------------------

    @Test
    fun bothPiecesOfAnImportKeepTheirCutsWithoutUsingKeyboardLanguages() {
        val app = app(KeepDictations.FOREVER)
        val id = cutOff()
        WavFile.writePcm16(File(dir, "$id.wav"), ShortArray(40 * WavFile.SAMPLE_RATE) { 1_000 })
        onMain {
            app.store.add(Take(id = id, audioFileName = "$id.wav", sourceKind = "import", state = TakeState.SILENT))
            app.rewriteTake(id)
        }
        until("written") { app.store.take(id)?.hasWords == true && app.isDone() }
        assertEquals(listOf(false, false), engine.microphoneRuns)
        assertEquals(listOf(false to true, true to false), engine.cuts)
    }

    @Test
    fun onlyDictationsUseThePhonesLanguagesWhenWrittenAgain() {
        val app = app(KeepDictations.FOREVER)
        for (kind in listOf("dictation", "import", "voice_note", "dictation")) {
            val id = cutOff()
            onMain {
                app.store.add(Take(id = id, audioFileName = "$id.wav", sourceKind = kind, state = TakeState.SILENT))
                app.rewriteTake(id)
            }
            until("written") { app.store.take(id)?.hasWords == true && app.isDone() }
        }
        assertEquals(listOf(true, false, false, true), engine.microphoneRuns)
    }

    @Test
    fun writingAgainHearsAQuietVoiceAndKeepsTheWordsWhenThereAreNoneNow() {
        val app = app(KeepDictations.FOREVER)
        val id = UUID.randomUUID().toString()
        // A quiet room, and then a whisper in it.
        val sound = ShortArray(2 * WavFile.SAMPLE_RATE) { if (it < WavFile.SAMPLE_RATE) 0 else if (it / 50 % 2 == 0) 60 else -60 }
        WavFile.writePcm16(File(dir.apply { mkdirs() }, "$id.wav"), sound)
        val take = Take(id = id, audioFileName = "$id.wav", durationSec = 2.0, text = "Whispered.", state = TakeState.WRITTEN)
        onMain { app.store.add(take) }

        engine.says = ""
        onMain { app.rewriteTake(id) }
        until("tried") { engine.runs == 1 && app.isDone() }
        assertTrue("${engine.loudest}", engine.loudest > 100 / 32768f)
        assertEquals(take, app.store.take(id))
        assertEquals(sentence(R.string.take_nothing_heard), app.ui.value.notice)

        engine.says = "Whispered again."
        onMain { app.rewriteTake(id) }
        until("written") { app.store.take(id)?.text == "Whispered again." && app.isDone() }
        assertNull("its own page shows it", app.ui.value.stageResult)
    }

    @Test
    fun writingAgainWithVoiceLockShowsNoStranger() {
        lockToAnotherVoice()
        val app = app(KeepDictations.FOREVER)
        val id = cutOff()
        onMain { app.store.add(Take(id = id, audioFileName = "$id.wav", durationSec = 2.0, state = TakeState.SILENT)) }
        onMain { app.rewriteTake(id) }
        until("tried") { engine.runs == 1 && app.isDone() }
        assertTrue(app.store.take(id)!!.voiceLockSuppressed)

        onMain { app.store.update(id) { it.copy(text = "Mine.", voiceLockSuppressed = false) } }
        onMain { app.rewriteTake(id) }
        until("tried again") { engine.runs == 2 && app.isDone() }
        assertEquals("Mine.", app.store.take(id)!!.text)
        assertFalse(app.store.take(id)!!.voiceLockSuppressed)
        assertEquals(sentence(R.string.notice_voice_lock_ignored), app.ui.value.notice)
    }

    // ---- With Never -----------------------------------------------------------

    @Test
    fun whatVoiceLockLeftOutStaysUntilTheAppIsClosed() {
        lockToAnotherVoice()
        val app = app()
        app.dictate()
        until("left out") { app.store.takes.value.singleOrNull()?.voiceLockSuppressed == true && app.isDone() }
        val id = app.store.takes.value.single().id
        onMain { app.startRecording(); app.discardRecording() }
        assertTrue("it can be tried again", app.store.audioFileFor(app.store.take(id)!!)!!.exists())
        assertTrue(app().store.takes.value.isEmpty())
        assertFalse(File(dir, "$id.wav").exists())
    }

    @Test
    fun wordsThatComeDuringTheNextDictationWaitInTheApp() {
        val app = app()
        engine.waitsFor = CompletableDeferred()
        engine.says = "One."
        app.dictate()
        until("it is being written") { engine.runs == 1 }
        onMain { app.startRecording() }
        engine.waitsFor!!.complete(Unit)
        until("written") { app.texts() == listOf("One.") && !app.ui.value.isTranscribing }
        assertNull("the microphone has its place", app.ui.value.stageResult)

        engine.says = "Two."
        onMain { app.stopAndTranscribe() }
        until("on the page") { app.ui.value.stageResult?.text == "Two." && app.isDone() }
        assertEquals(listOf("One."), app.texts())
    }

    @Test
    fun wordsNobodyLookedAtWaitInTheApp() {
        val hidden = app(onScreen = false)
        hidden.dictate()
        until("written") { hidden.texts() == listOf("Said before the call.") && hidden.isDone() }
        assertNull(hidden.ui.value.stageResult)
        val next = app()
        assertEquals("Android ended the app meanwhile", listOf("Said before the call."), next.texts())

        onMain { next.store.delete(next.store.takes.value.single().id) }
        next.dictate()
        until("on the page") { next.ui.value.stageResult?.text == "Said before the call." && next.isDone() }
        assertTrue(next.store.takes.value.isEmpty())

        onMain { next.isOnScreen = false; next.settings.setAutoCopy(true) }
        next.dictate()
        until("copied") { next.ui.value.notice == Notice.Copied && next.isDone() }
        assertTrue(next.store.takes.value.isEmpty())
    }

    @Test
    fun aJoinedDictationIsGoneOnceItsWordsAreShown() {
        for (onScreen in listOf(true, false)) {
            val app = app(onScreen = onScreen)
            val id = cutOff()
            onMain { app.store.add(Take(id = id, audioFileName = "$id.wav", durationSec = 2.0, text = "First.", state = TakeState.WRITTEN)) }
            onMain { app.startContinuation(id); app.stopAndTranscribe() }
            val joined = "First.\n\nSaid before the call."
            if (onScreen) {
                until("shown") { app.ui.value.stageResult?.text == joined && app.isDone() }
                assertTrue(app.store.takes.value.isEmpty())
                assertEquals(listOf("takes.json"), dir.list()!!.toList())
            } else {
                until("waits") { app.texts() == listOf(joined) && app.isDone() }
                assertEquals(listOf(joined), app().texts())
            }
        }
    }

    // ---- What a recording costs ----------------------------------------------------

    @Test
    fun aSoundChangesOnlyWhatShowsIt() {
        val app = app()
        onMain { app.startRecording() }
        val pages = AtomicInteger()
        val meters = AtomicInteger()
        val watching = scope.launch {
            launch { app.ui.drop(1).collect { pages.incrementAndGet() } }
            launch { app.sound.drop(1).collect { meters.incrementAndGet() } }
        }
        val end = System.nanoTime() + 10_000_000_000
        while (meters.get() < 10 && System.nanoTime() < end) {
            microphone.durationSeconds += 0.05
            Thread.sleep(10)
        }
        onMain { watching.cancel() }
        assertTrue("the time goes on", meters.get() >= 10)
        assertEquals("and no page is composed for it", 0, pages.get())
    }

    @Test
    fun aRecordingNobodySeesIsLookedAtFourTimesASecond() {
        val app = app()
        val asked = AtomicInteger()
        onMain { app.startRecording(); app.isOnScreen = false }
        val watching = scope.launch { app.sound.drop(1).collect { asked.incrementAndGet() } }
        val start = System.nanoTime()
        while (asked.get() < 5 && System.nanoTime() - start < 10_000_000_000) {
            microphone.durationSeconds += 0.05
            Thread.sleep(5)
        }
        val passed = (System.nanoTime() - start) / 1_000_000
        onMain { watching.cancel() }
        assertTrue("$passed ms", passed >= 900)
    }

    // ---- What Android and the person do meanwhile ----------------------------------

    @Test
    fun wordsOfADeletedDictationAreNotCopied() {
        val app = app(KeepDictations.FOREVER, copies = true)
        engine.waitsFor = CompletableDeferred()
        app.dictate()
        until("the engine works") { engine.runs == 1 }
        onMain { app.deleteTake(app.store.takes.value.single().id) }
        engine.waitsFor!!.complete(Unit)
        until("written") { app.isDone() }
        assertEquals("it can still be undone", Notice.DeleteUndo, app.ui.value.notice)
        assertNull(app.ui.value.stageResult)
        onMain { app.undoDelete() }
        assertEquals(listOf("Said before the call."), app.texts())
    }

    @Test
    fun aRecordingThatNeedsThePageEndsWithIt() {
        val app = app(KeepDictations.FOREVER)
        context.allowsServices = false
        onMain { app.startRecording() }
        assertTrue("it goes on while the page is there", onMain { app.ui.value.isRecording })
        onMain { app.isOnScreen = false }
        until("what was heard is written") { app.texts() == listOf("Said before the call.") && app.isDone() }
        assertEquals(Notice.Error("sentence ${R.string.notice_microphone_stopped}"), app.ui.value.notice)

        // With the notification it goes on in other apps, until Android takes it back.
        context.allowsServices = true
        onMain { app.isOnScreen = true; app.startRecording(); app.isOnScreen = false }
        assertTrue(onMain { app.ui.value.isRecording })
        onMain { app.onNotificationRefused() }
        assertFalse(onMain { app.ui.value.isRecording })
        until("written too") { app.texts().size == 2 && app.isDone() }
    }
}
