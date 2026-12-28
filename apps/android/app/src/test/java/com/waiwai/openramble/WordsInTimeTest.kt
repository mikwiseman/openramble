package com.waiwai.openramble

import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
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
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.Executors

/** What a person waits for when a recording ends, and what is done before that. */
class WordsInTimeTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private class Microphone : AudioRecorder() {
        private var hear: ((FloatArray) -> Unit)? = null
        override var isRecording = false
        override val durationSeconds = 2.0
        override var brokenOff: CaptureEnd? = null

        override fun start(destination: File, append: Boolean, onFrame: ((FloatArray) -> Unit)?) {
            hear = onFrame
            isRecording = true
        }

        override fun recentSamples(maxSeconds: Int) = FloatArray(maxSeconds * WavFile.SAMPLE_RATE) { 0.1f }

        fun hears(level: Float, seconds: Int) = repeat(seconds * 10) {
            hear?.invoke(FloatArray(WavFile.SAMPLE_RATE / 10) { level })
        }
    }

    private class Engine : SpeechEngine() {
        val woken = CompletableDeferred<Unit>()
        val previews = CompletableDeferred<Any?>()
        val phrase = CompletableDeferred<Int>()
        val cutShort = CompletableDeferred<Any>()
        override val isReady = true

        override suspend fun wake() {
            woken.complete(Unit)
        }

        override fun abortWorkOf(owner: Any) {
            cutShort.complete(owner)
        }

        /** The preview goes on until it is cut short, and there is one engine. */
        override suspend fun recognize(
            samples: FloatArray,
            ownerEmbedding: FloatArray?,
            fddt: FloatArray?,
            owner: Any?,
            marks: Boolean,
            fromMicrophone: Boolean,
        ): RecognizeResult {
            if (previews.complete(owner)) {
                assertEquals(owner, cutShort.await())
                return RecognizeResult("aborted")
            }
            cutShort.await()
            phrase.complete(samples.size)
            return RecognizeResult("ok", "A phrase.")
        }
    }

    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val microphone = Microphone()
    private val engine = Engine()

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

    @Test
    fun theModelIsReadWhileThePersonSpeaksAndAPhraseDoesNotWaitForThePreview() = runBlocking {
        val context = FakeTestContext(tmp.root)
        withContext(main) {
            DictationController(
                context = context,
                scope = scope,
                store = TakeStore(File(tmp.root, "takes")),
                wordBook = WordBook(File(tmp.root, "words.json")),
                settings = AppSettings(context),
                engine = engine,
                recorder = microphone,
                text = { "sentence $it" },
            ).startRecording()
        }
        withTimeout(20_000) {
            engine.woken.await()
            engine.previews.await()
            microphone.hears(level = 0.3f, seconds = 16)
            microphone.hears(level = 0f, seconds = 1)
            val phrase = engine.phrase.await()
            assertEquals(16, phrase / WavFile.SAMPLE_RATE)
        }
    }
}
