package com.waiwai.openramble

import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.KeyboardField
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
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

/** However a recording ends, its words reach the person: in the field they were for, or in the app. */
class WordsArriveTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private class Microphone : AudioRecorder() {
        private var file: File? = null
        override var isRecording = false
        override val durationSeconds = 2.0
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
        override val isReady = true
        override suspend fun recognize(
            samples: FloatArray,
            ownerEmbedding: FloatArray?,
            fddt: FloatArray?,
            owner: Any?,
            marks: Boolean,
        ): RecognizeResult {
            runs++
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
    private fun app(keep: KeepDictations = KeepDictations.NEVER) = onMain {
        AppSettings(context).setKeepDictations(keep)
        DictationController(
            context = context,
            scope = scope,
            store = TakeStore(dir),
            wordBook = WordBook(File(tmp.root, "words.json")),
            settings = AppSettings(context),
            engine = engine,
            recorder = microphone,
            text = { "a sentence" },
        ).also { it.writeWhatWasCutOff() }
    }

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
}
