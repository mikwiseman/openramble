package com.waiwai.openramble

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.app.Instrumentation
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityNodeInfo
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.KeyboardField
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.RecordingService
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.flow.MutableStateFlow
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
 * With `-e only` it does one thing for `-e seconds` while the script makes calls, and looks at what is left of the
 * recording: `goes-on` after a short break, `ends` in a long one, `whole` where nothing takes the microphone, `fails`
 * when it was begun during a call. `typed` and `hidden` dictate with the voice keyboard into another app, and the script
 * lets the screen go dark or hides the keys. `killed` records until the app is ended, and `afterwards` finds that recording.
 * With `-e keep yes` the sound stays on the phone.
 */
class RealMicrophone : Instrumentation() {
    private lateinit var app: OpenRambleApp
    private var only: String? = null
    private var clock = 0L
    private var keeps = false
    private val beside = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val folder by lazy { File(app.cacheDir, "microphone-test").apply { if (only != "afterwards") deleteRecursively() } }

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        only = arguments?.getString("only")
        clock = (arguments?.getString("seconds")?.toLong() ?: 20L) * 1_000
        keeps = arguments?.getString("keep") != null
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
            when (only) {
                null -> {
                    once()
                    again()
                    paused()
                    discarded()
                    keyboard()
                    anything()
                    howLongThePageStoodStill()
                }
                "killed" -> killed()
                "afterwards" -> afterwards()
                "bare" -> bare()
                else -> interrupted(only!!)
            }
        }.exceptionOrNull()
        if (!keeps) folder.deleteRecursively()
        if (failure != null) say("failed: ${Log.getStackTraceString(failure)}")
        finish(if (failure == null) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle())
    }

    /** The app's own page and notification with an empty library and [microphoneThread]. */
    private inner class Phone(
        microphoneThread: CoroutineDispatcher? = beside,
        takes: File = File(folder, "${SystemClock.uptimeMillis()}"),
    ) {
        val recorder = AudioRecorder()
        val dictation = DictationController(
            context = app,
            scope = app.container.scope,
            store = TakeStore(takes),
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

    private class State(val name: String, val at: Long) {
        var ms = 0L
    }

    private fun Phone.state() = dictation.ui.value.let { ui ->
        when {
            ui.paused -> "paused"
            ui.isRecording -> "listens"
            ui.isTranscribing -> "writes"
            else -> "rests"
        }
    }

    /** Nobody touches the phone for so long, and then the recording is ended if it still runs. */
    private fun interrupted(what: String) = Phone().run {
        val began = SystemClock.elapsedRealtime()
        val states = mutableListOf<State>()
        if (what in listOf("typed", "hidden")) speakIntoTheKeyboard() else ask { begin() }
        say("records")
        while (true) {
            val now = SystemClock.elapsedRealtime() - began
            var name = ""
            var heard = 0.0
            runOnMainSync {
                name = state()
                heard = seconds
            }
            states.lastOrNull()?.let { it.ms = now - it.at }
            if (states.lastOrNull()?.name != name) {
                states += State(name, now)
                say("%5.1f s: %s, %.1f s heard%s".format(now / 1e3, name, heard, dictation.ui.value.notice?.let { ", $it" } ?: ""))
            }
            if (now >= clock) break
            Thread.sleep(20)
        }
        val endedItself = !dictation.ui.value.isRecording
        ask { dictation.stopAndTranscribe() }
        done()
        val paused = states.filter { it.name == "paused" }.sumOf { it.ms } / 1e3
        val listened = states.filter { it.name == "listens" }.sumOf { it.ms } / 1e3
        say("$what: ${lengths.size} dictations of ${lengths.map { "%.2f".format(it) }} s, listened %.2f s, paused %.2f s".format(listened, paused))
        // It opens in the first third of a second.
        fun one(leftOut: Double = .5) =
            check(lengths.size == 1 && lengths[0] in listened - leftOut..listened + 1.0) { "it does not hold what was said" }
        // Android itself hands out nothing for up to a second when a call is answered, and the page sees it a little later.
        fun oneWithABreak() = one(leftOut = 2.0)
        when (what) {
            "goes-on" -> {
                oneWithABreak()
                check(!endedItself && paused > 1) { "it did not wait and go on" }
            }
            "ends" -> {
                oneWithABreak()
                check(endedItself && paused in 44.5..46.0) { "it did not end after 45 s" }
                check(states.dropWhile { it.name != "paused" }.none { it.name == "listens" }) { "it listens again" }
            }
            "whole" -> {
                one()
                check(!endedItself && abs(lengths[0] - (clock / 1e3 - paused)) < 1.0) { "something is missing" }
            }
            "typed" -> {
                one()
                check(!endedItself) { "the dark ended it" }
            }
            "hidden" -> {
                one()
                check(endedItself) { "nobody sees the red button, and the microphone is open" }
                val take = dictation.store.takes.value.single()
                check(take.unseen && take.text == "Said.") { "its words do not wait in the app: $take" }
            }
            "fails" -> check(lengths.isEmpty() && listened + paused < 3) { "it waited for the end of the call" }
            else -> error("unknown: $what")
        }
        say("$what: ok")
    }

    /** Presses the red button of the voice keyboard, which stands under a field of [OtherApp]. */
    private fun Phone.speakIntoTheKeyboard() {
        val phase = app.container.modelSetup.javaClass.getDeclaredField("_phase").apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        (phase.get(app.container.modelSetup) as MutableStateFlow<ModelPhase>).value = ModelPhase.Ready(folder)
        dictation.isOnScreen = false
        app.startActivity(
            Intent().setClassName("${app.packageName}.test", OtherApp::class.java.name)
                .putExtra("field", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        val automation = uiAutomation
        automation.serviceInfo = automation.serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS }
        val name = AppLanguage.localized(app).getString(R.string.tile_label)
        fun AccessibilityNodeInfo.find(): AccessibilityNodeInfo? = if (contentDescription == name) this else
            (0 until childCount).firstNotNullOfOrNull { getChild(it)?.find() }
        val end = SystemClock.uptimeMillis() + 20_000
        while (!dictation.ui.value.isRecording) {
            check(SystemClock.uptimeMillis() < end) { "no keyboard: ${automation.windows}" }
            automation.windows.firstNotNullOfOrNull { it.root?.find() }?.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            Thread.sleep(500)
        }
        check(dictation.ui.value.fromKeyboard)
    }

    /** Android's microphone without Ramble: what does it hand out while a call is answered? */
    @android.annotation.SuppressLint("MissingPermission")
    private fun bare() {
        val rate = 16_000
        val size = maxOf(2 * android.media.AudioRecord.getMinBufferSize(rate, 16, 2), 8192)
        val record = android.media.AudioRecord(6, rate, 16, 2, size)
        val began = SystemClock.elapsedRealtime()
        fun now() = (SystemClock.elapsedRealtime() - began) / 1e3
        record.registerAudioRecordingCallback({ it.run() }, object : android.media.AudioManager.AudioRecordingCallback() {
            override fun onRecordingConfigChanged(configs: List<android.media.AudioRecordingConfiguration>) =
                say("bare %.2f s: silenced %s".format(now(), configs.map { it.isClientSilenced }))
        })
        record.startRecording()
        say("records")
        val samples = ShortArray(1600)
        var got = 0L
        var zeros = false
        while (now() < clock / 1e3) {
            val before = now()
            val count = record.read(samples, 0, samples.size)
            got += count
            val isZero = samples.all { it == 0.toShort() }
            if (now() - before > .25) say("bare %.2f s: nothing for %.2f s".format(now(), now() - before))
            if (isZero != zeros) say("bare %.2f s: %s, %.2f s handed out".format(now(), if (isZero) "zeros" else "sound", got / 16e3))
            zeros = isZero
        }
        say("bare: %.2f s handed out of %.2f s".format(got / 16e3, now()))
        record.release()
    }

    private fun killed(): Unit = Phone(takes = File(folder, "killed")).run {
        ask { begin() }
        say("records")
        var last = ""
        val end = SystemClock.elapsedRealtime() + clock
        while (SystemClock.elapsedRealtime() < end) {
            val now = state()
            if (now != last) say("$now, %.1f s heard".format(seconds))
            last = now
            Thread.sleep(20)
        }
        error("nobody ended the app")
    }

    private fun afterwards() = Phone(takes = File(folder, "killed")).run {
        until("the list is there") { dictation.store.takes.value.isNotEmpty() }
        val take = dictation.store.takes.value.single()
        val file = checkNotNull(dictation.store.audioFileFor(take)) { "no sound" }
        val heard = checkNotNull(WavFile.Reader.open(file)).use { it.samples / it.sampleRate.toDouble() }
        say("afterwards: %.2f s in the list, %.2f s in the file, ${take.state}".format(take.durationSec, heard))
        check(heard >= clock / 1e3 && abs(heard - take.durationSec) < 0.01) { "something is missing" }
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
