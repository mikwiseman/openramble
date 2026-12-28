package com.waiwai.openramble

import com.waiwai.openramble.engine.EngineWork
import com.waiwai.openramble.engine.NativeBridge
import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.KeyboardField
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
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

/** A person ends a recording a moment after the last word, and by then the phone knows it. */
class WordsEarlyTest {
    @get:Rule
    val tmp = TemporaryFolder()

    /** Hears what the test lets it hear, and writes all of it down. */
    private class Microphone : AudioRecorder() {
        private var file: File? = null
        private var hear: ((FloatArray) -> Unit)? = null
        private var sound = FloatArray(0)

        @Volatile
        override var isRecording = false
        override val durationSeconds get() = sound.size.toDouble() / RATE
        override var brokenOff: CaptureEnd? = null

        /** Without it there is no preview. */
        @Volatile
        var isPreviewed = false
        override fun recentSamples(maxSeconds: Int) = FloatArray(if (isPreviewed) 2 * RATE else 0) { 0.3f }

        override fun start(destination: File, append: Boolean, onFrame: ((FloatArray) -> Unit)?) {
            file = destination
            hear = onFrame
            if (!append) sound = FloatArray(0)
            isRecording = true
        }

        override fun stop(): Pair<File?, Double> {
            isRecording = false
            return file!!.also { WavFile.writeFloats(it, sound) } to durationSeconds
        }

        fun hears(level: Float, seconds: Double) = repeat((seconds * 10).toInt()) {
            val frame = FloatArray(RATE / 10) { level }
            sound += frame
            hear?.invoke(frame)
        }
    }

    private class Engine : SpeechEngine() {
        val asked = CopyOnWriteArrayList<Int>()
        val done = CopyOnWriteArrayList<Int>()
        val judged = CopyOnWriteArrayList<Pair<Int, Int>>()

        /** How each preview ended: cut short, or not. */
        val previews = CopyOnWriteArrayList<CompletableDeferred<Boolean>>()

        @Volatile
        var waitsFor: CompletableDeferred<Unit>? = null

        @Volatile
        var hearsAWhisper = false
        override val isReady = true
        override fun abortWorkOf(owner: Any) {
            if (owner is EngineWork) waitsFor?.complete(Unit) else previews.lastOrNull()?.complete(true)
        }

        /** The word it hears says how long the sound was. */
        override suspend fun recognize(
            samples: FloatArray,
            ownerEmbedding: FloatArray?,
            fddt: FloatArray?,
            owner: Any?,
            marks: Boolean,
            fromMicrophone: Boolean,
        ): RecognizeResult {
            if (!marks) {
                val preview = CompletableDeferred<Boolean>().also { previews += it }
                return if (preview.await()) RecognizeResult("aborted") else RecognizeResult("ok", "Previewed.")
            }
            asked += samples.size
            waitsFor?.await()
            done += samples.size
            val word = "Word%.1f".format(java.util.Locale.ROOT, samples.size / RATE.toDouble())
            return RecognizeResult("ok", word, listOf(NativeTimedWord(word, 500, 900)))
        }

        override suspend fun isQuietAfter(samples: FloatArray, cut: Int): Boolean {
            judged += samples.size to cut
            return !hearsAWhisper && super.isQuietAfter(samples, cut)
        }
    }

    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val microphone = Microphone()
    private val engine = Engine()
    private val context by lazy { FakeTestContext(tmp.root) }
    private lateinit var app: DictationController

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
        app = onMain {
            AppSettings(context).setKeepDictations(KeepDictations.FOREVER)
            AppSettings(context).setAutoCopy(false)
            DictationController(
                context = context,
                scope = scope,
                store = TakeStore(File(tmp.root, "files/takes")),
                wordBook = WordBook(File(tmp.root, "words.json")),
                settings = AppSettings(context),
                engine = engine,
                recorder = microphone,
                text = { "sentence $it" },
            ).also { it.isOnScreen = true }
        }
    }

    @After
    fun end() {
        scope.cancel()
        main.close()
    }

    private fun <T> onMain(work: () -> T): T = runBlocking { withContext(main) { work() } }

    private fun until(what: String, isSo: () -> Boolean) {
        val end = System.nanoTime() + 10_000_000_000
        while (!onMain(isSo)) {
            assertTrue("never: $what", System.nanoTime() < end)
            Thread.sleep(2)
        }
    }

    private fun says(seconds: Double) = microphone.hears(0.3f, seconds)
    private fun isQuiet(seconds: Double, level: Float = 0.001f) = microphone.hears(level, seconds)
    private fun samples(seconds: Double) = (seconds * RATE).toInt()

    /** The words of the recording that ends now. */
    private fun ends(): String {
        onMain { app.stopAndTranscribe() }
        until("written") { !app.ui.value.isTranscribing && app.store.takes.value.firstOrNull()?.hasWords == true }
        return app.store.takes.value.first().text
    }

    @Test
    fun theWordsAreOnTheScreenBeforeTheEndAndAreTheOnesThatAreKept() {
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("seen while it goes on") { app.ui.value.liveDraft == "Word4.4" }
        isQuiet(0.4)
        assertEquals("Word4.4", ends())
        assertEquals("nothing is recognized twice", listOf(samples(4.4)), engine.asked)
        assertEquals(0.5, app.store.takes.value.single().words.single().startSec, 0.001)
    }

    @Test
    fun theyGoIntoTheFieldOfTheKeyboardAsWell() {
        val field = mutableListOf<String>()
        onMain { app.startRecording(KeyboardField("com.example.chat") { field += it; true }) }
        says(4.0)
        isQuiet(1.0)
        ends()
        assertEquals(listOf("Word4.4"), field)
        assertEquals(1, engine.asked.size)
    }

    @Test
    fun aRecordingThatEndsWhileTheyAreRecognizedWaitsForThem() {
        engine.waitsFor = CompletableDeferred()
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("it runs") { engine.asked.size == 1 }
        onMain { app.stopAndTranscribe() }
        Thread.sleep(50)
        assertTrue("only a preview is cut short at the end", engine.done.isEmpty())
        engine.waitsFor!!.complete(Unit)
        until("written") { app.store.takes.value.firstOrNull()?.text == "Word4.4" }
        assertEquals(1, engine.asked.size)
    }

    @Test
    fun aSoftLastWordIsNeverLost() {
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("recognized") { engine.done.size == 1 }
        // Softer than what counts as speech while it is heard, and louder than a room.
        isQuiet(0.6, level = 0.01f)
        isQuiet(0.4)
        assertEquals("all of it is heard again", "Word5.5", ends())
        assertEquals("judged with two seconds before it", samples(3.1) to samples(2.0), engine.judged.first())

        engine.judged.clear()
        engine.hearsAWhisper = true
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(1.0)
        assertEquals("Word5.0", ends())
    }

    @Test
    fun speakingOnTakesAllOfItTogether() {
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("recognized") { engine.done.size == 1 }
        says(3.0)
        assertEquals("Word7.5", ends())
        assertEquals(listOf(samples(4.4), samples(7.5)), engine.asked)
    }

    @Test
    fun aLongRecordingIsAllRecognizedWhenItEnds() {
        onMain { app.startRecording() }
        says(16.0)
        isQuiet(1.0)
        until("the phrase, by what was recognized at its pause") { app.ui.value.liveDraft == "Word16.4" }
        says(5.0)
        isQuiet(0.5)
        until("and what came after it") { app.ui.value.liveDraft == "Word16.4 Word6.1" }
        assertEquals("Word16.4 Word6.1", ends())
        assertEquals(listOf(samples(16.4), samples(6.05)), engine.asked)
        val words = app.store.takes.value.single().words
        assertEquals(listOf(0.5, 16.35 + 0.5), words.map { it.startSec })
    }

    /** It used to be heard again with the phrase before it, all of it, when the room was not quite silent. */
    @Test
    fun aLongPauseAtTheEndIsNotHeardAgain() {
        onMain { app.startRecording() }
        says(16.0)
        isQuiet(2.0)
        assertEquals("Word16.4", ends())
        assertEquals(1, engine.asked.size)
    }

    @Test
    fun aRecordingThatWasPausedIsWrittenAsAWhole() {
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("recognized") { engine.done.size == 1 }
        onMain { app.pauseRecording(); app.resumeRecording() }
        says(3.0)
        isQuiet(0.6)
        assertEquals("Word8.1", ends())
    }

    @Test
    fun oneThatIsThrownAwayNeedsTheEngineNoMore() {
        engine.waitsFor = CompletableDeferred()
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("it runs") { engine.asked.size == 1 }
        onMain { app.discardRecording() }
        assertTrue("it is cut short at once", engine.waitsFor!!.isCompleted)
        until("undo") { app.ui.value.notice != null }
        onMain { app.undoDiscard() }
        until("written") { app.store.takes.value.firstOrNull()?.text == "Word4.5" }
    }

    /** Its words are on their way, and the next recording has begun with none. */
    @Test
    fun wordsOfTheRecordingBeforeAreNotShownInTheNextOne() {
        engine.waitsFor = CompletableDeferred()
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("it runs") { engine.asked.size == 1 }
        val runs = engine.waitsFor!!
        engine.waitsFor = null
        val drafts = CopyOnWriteArrayList<String>()
        onMain { app.stopAndTranscribe(); app.startRecording() }
        runs.complete(Unit)
        until("written") { drafts += app.ui.value.liveDraft; app.store.takes.value.firstOrNull()?.hasWords == true }
        assertEquals(setOf(""), drafts.toSet())
        onMain { app.discardRecording() }
    }

    // ---- And the preview --------------------------------------------------------------

    @Test
    fun atAPauseThePreviewHasNothingToAdd() {
        microphone.isPreviewed = true
        onMain { app.startRecording() }
        says(4.0)
        isQuiet(0.5)
        until("seen") { app.ui.value.liveDraft == "Word4.4" }
        Thread.sleep(2_200)
        assertTrue("nobody has spoken since", engine.previews.isEmpty())
        onMain { app.discardRecording() }
    }

    /** On a slow phone every preview could be cut short by the next pause, and nobody would see a word. */
    @Test
    fun aPreviewMakesRoomAndTheNextOneIsLetThrough() {
        microphone.isPreviewed = true
        engine.waitsFor = CompletableDeferred()
        onMain { app.startRecording() }
        says(4.0)
        until("the preview runs") { engine.previews.size == 1 }
        isQuiet(0.5)
        assertTrue("it is cut short", engine.previews[0].isCompleted)
        says(6.0)
        until("the next one runs") { engine.previews.size == 2 }
        // The engine does one thing at a time: what is heard at the pause comes after the preview.
        engine.waitsFor = CompletableDeferred()
        isQuiet(0.5)
        assertFalse("and is waited for", engine.previews[1].isCompleted)
        engine.previews[1].complete(false)
        until("seen") { app.ui.value.liveDraft == "Previewed." }
        onMain { app.discardRecording() }
    }

    private companion object {
        const val RATE = WavFile.SAMPLE_RATE
    }
}
