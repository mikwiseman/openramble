package com.waiwai.openramble

import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.app.Instrumentation
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.KeyboardField
import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.RecordingService
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.random.Random

/**
 * Records with the microphone that is there, in the app that is there, faster than a microphone opens. Only the
 * words are made up. What it records goes into a folder of its own and is deleted at the end.
 * scripts/test-android-microphone.sh runs it on a phone or an emulator.
 *
 * `-e only call` waits for a call instead, and looks at what is left of the recording.
 */
class RealMicrophone : Instrumentation() {
    private lateinit var app: OpenRambleApp
    private var only: String? = null
    private val beside = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val folder by lazy { File(app.cacheDir, "microphone-test").apply { deleteRecursively() } }

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        only = arguments?.getString("only")
        start()
    }

    override fun callApplicationOnCreate(app: Application) {
        check(app.packageName.endsWith(".dev")) { "only in the test build" }
        super.callApplicationOnCreate(app)
        this.app = app as OpenRambleApp
    }

    override fun onStart() {
        // This thread begins before the app does.
        waitForIdleSync()
        val failure = runCatching {
            startActivitySync(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            waitForIdleSync()
            if (only == "call") {
                call()
            } else {
                once()
                again()
                paused()
                discarded()
                keyboard()
                anything()
                howLongThePageStoodStill()
            }
        }.exceptionOrNull()
        folder.deleteRecursively()
        if (failure != null) say("failed: ${Log.getStackTraceString(failure)}")
        finish(if (failure == null) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle())
    }

    /** The app's own page and notification with an empty library and [microphoneThread]. */
    private inner class Phone(microphoneThread: CoroutineDispatcher? = beside) {
        val recorder = AudioRecorder()
        val dictation = DictationController(
            context = app,
            scope = app.container.scope,
            store = TakeStore(File(folder, "${SystemClock.uptimeMillis()}")),
            wordBook = app.container.wordBook,
            settings = app.container.settings,
            engine = MadeUpWords(),
            statsStore = RambleStatsStore(File(folder, "stats.json")),
            recorder = recorder,
            microphoneThread = microphoneThread,
        )

        init {
            AppContainer::class.java.getDeclaredField("dictation").apply { isAccessible = true }.set(app.container, dictation)
            dictation.isOnScreen = true
        }

        val seconds get() = dictation.sound.value.elapsedSec
        val lengths get() = dictation.store.takes.value.map { it.durationSec }

        fun begin(field: KeyboardField? = null) = check(dictation.startRecording(field)) { "it did not begin" }

        fun ask(what: Phone.() -> Unit) = runOnMainSync { what() }

        fun until(what: String, isSo: Phone.() -> Boolean) {
            val end = SystemClock.uptimeMillis() + 20_000
            while (true) {
                var there = false
                runOnMainSync { there = isSo() }
                if (there) return
                check(SystemClock.uptimeMillis() < end) {
                    "never: $what. ${dictation.ui.value} at $seconds, the microphone ${recorder.isRecording} ${recorder.brokenOff}"
                }
                Thread.sleep(5)
            }
        }

        /** Everything asked until now has been answered, and nothing is open that is not shown. */
        fun settled() {
            runBlocking { withContext(beside) {} }
            runOnMainSync {
                val ui = dictation.ui.value
                check((ui.isRecording && !ui.paused) == recorder.isRecording) {
                    "the page says ${ui.isRecording} paused ${ui.paused}, the microphone ${recorder.isRecording}"
                }
            }
        }

        fun done() {
            until("everything is written") { !dictation.ui.value.isRecording && !dictation.ui.value.isTranscribing }
            settled()
            until("the notification is gone") { !isNotified() }
            for (take in dictation.store.takes.value) {
                val file = checkNotNull(dictation.store.audioFileFor(take)) { "a dictation without its sound" }
                val heard = checkNotNull(WavFile.Reader.open(file)).use { it.samples / it.sampleRate.toDouble() }
                check(abs(heard - take.durationSec) < 0.01) { "it says ${take.durationSec} and holds $heard" }
            }
        }

        fun expect(what: String, count: Int, seconds: ClosedFloatingPointRange<Double>) {
            done()
            check(lengths.size == count && lengths.all { it in seconds }) { "$what: $lengths" }
            say("$what: ok, ${lengths.map { "%.2f".format(it) }} s")
        }
    }

    private class MadeUpWords : SpeechEngine() {
        override val isReady = true
        override suspend fun recognize(
            samples: FloatArray,
            ownerEmbedding: FloatArray?,
            fddt: FloatArray?,
            owner: Any?,
            marks: Boolean,
        ) = RecognizeResult("ok", "Said.")
    }

    @Suppress("DEPRECATION") // It still answers for the app's own services.
    private fun isNotified() = app.getSystemService(ActivityManager::class.java).getRunningServices(100)
        .any { it.service.className == RecordingService::class.java.name }

    // ---- What a person does ---------------------------------------------------------

    private fun once() = Phone().run {
        ask { begin() }
        until("a second is heard") { seconds >= 1.0 }
        check(isNotified()) { "nothing says that the microphone is on" }
        ask { dictation.stopAndTranscribe() }
        expect("one dictation", 1, 1.0..2.5)
    }

    /** A double tap, and a recording that begins while the one before still closes. */
    private fun again() = Phone().run {
        repeat(20) { ask { begin(); dictation.stopAndTranscribe() } }
        repeat(3) {
            ask { begin() }
            until("half a second is heard") { seconds >= 0.5 && recorder.isRecording }
            ask { dictation.stopAndTranscribe(); begin(); dictation.stopAndTranscribe() }
        }
        done()
        val whole = lengths.filter { it >= 0.5 }
        check(whole.size == 3) { "three were spoken: $lengths" }
        say("quick taps: ok")
    }

    private fun paused() = Phone().run {
        ask { begin() }
        until("a second is heard") { seconds >= 1.0 }
        // Faster than Android starts and stops the service with the notification.
        repeat(20) { ask { dictation.pauseRecording(); dictation.resumeRecording() } }
        ask { dictation.pauseRecording() }
        settled()
        val before = seconds
        Thread.sleep(1_000)
        ask { dictation.resumeRecording() }
        until("another second is heard") { seconds >= before + 1.0 }
        ask { dictation.stopAndTranscribe() }
        // The second of silence is not in it.
        expect("paused and resumed", 1, before + 1.0..before + 1.9)
    }

    private fun discarded() = Phone().run {
        ask { begin() }
        until("a second is heard") { seconds >= 1.0 }
        ask { dictation.discardRecording(); begin() }
        until("half a second is heard") { seconds >= 0.5 }
        ask { dictation.stopAndTranscribe() }
        expect("discarded, and another", 1, 0.5..1.4)
        ask { begin(); dictation.discardRecording() }
        done()
        check(lengths.size == 1) { "discarded, and it is there: $lengths" }
    }

    /** The voice keyboard is hidden while the microphone opens, and later. */
    private fun keyboard() = Phone().run {
        val written = mutableListOf<String>()
        val field = KeyboardField(null) { written.add(it) }
        ask { begin(field); dictation.stopAndTranscribe() }
        done()
        ask { begin(field) }
        until("a second is heard") { seconds >= 1.0 }
        ask { dictation.stopAndTranscribe() }
        done()
        check(written.lastOrNull() == "Said.") { "the field got $written" }
        say("keyboard: ok")
    }

    private fun anything() = Phone().run {
        val chance = Random(20261223)
        repeat(300) { step ->
            ask {
                when (chance.nextInt(6)) {
                    0, 1 -> begin()
                    2 -> dictation.stopAndTranscribe()
                    3 -> dictation.pauseRecording()
                    4 -> dictation.resumeRecording()
                    else -> if (chance.nextInt(3) == 0) dictation.discardRecording()
                }
            }
            if (chance.nextInt(3) == 0) Thread.sleep(chance.nextLong(120))
            if (step % 10 == 0) settled()
        }
        ask { dictation.stopAndTranscribe() }
        done()
        say("300 taps in any order: ok, ${lengths.size} dictations")
    }

    /** What the page waited for with the microphone opened in place, as before, and beside it. */
    private fun howLongThePageStoodStill() {
        for ((name, thread) in listOf("in place" to null, "beside the page" to beside)) {
            val phone = Phone(thread)
            val opening = mutableListOf<Double>()
            val closing = mutableListOf<Double>()
            repeat(10) {
                phone.ask { opening += ms { begin() } }
                phone.until("it is heard") { seconds >= 0.3 }
                phone.ask { closing += ms { dictation.stopAndTranscribe() } }
                phone.done()
            }
            say(
                "the page waits, $name: to begin %.1f ms (longest %.1f), to end %.1f ms (longest %.1f)"
                    .format(opening.sorted()[5], opening.max(), closing.sorted()[5], closing.max()),
            )
        }
    }

    // ---- A call ---------------------------------------------------------------------

    private fun call() = Phone().run {
        ask { begin() }
        until("a second is heard") { seconds >= 1.0 }
        say("waits for a call")
        val end = SystemClock.uptimeMillis() + 45_000
        while (dictation.ui.value.isRecording && SystemClock.uptimeMillis() < end) Thread.sleep(50)
        check(!dictation.ui.value.isRecording) { "the call did not take the microphone" }
        expect("a call", 1, 1.0..60.0)
    }

    private inline fun ms(work: () -> Unit): Double {
        val began = System.nanoTime()
        work()
        return (System.nanoTime() - began) / 1e6
    }

    private fun say(line: String) {
        sendStatus(0, Bundle().apply { putString(REPORT_KEY_STREAMRESULT, "MICROPHONE $line\n") })
    }
}
