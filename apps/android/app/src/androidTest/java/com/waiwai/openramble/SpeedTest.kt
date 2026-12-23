package com.waiwai.openramble

import android.Manifest
import android.app.Activity
import android.app.Application
import android.app.Instrumentation
import android.app.UiAutomation
import android.content.Context
import android.content.Intent
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Debug
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.util.Printer
import android.view.Choreographer
import android.view.FrameMetrics
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.view.inspector.WindowInspector
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getAllSemanticsNodes
import androidx.compose.ui.semantics.getOrNull
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.OpenRambleImeService
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.sin

/**
 * Walks through the app as a person with years of History does, and says how long its pictures took, in lines
 * that begin with SPEED. The app is the real one. Only the microphone, the words it hears and the model are made
 * up, and so is everything in History. It runs in the test build only, whose files are not those of the app that
 * people have, and it does not touch a History that somebody really spoke.
 *
 *     adb shell am instrument -w -e only fill    is.waiwai.dictation.dev.test/com.waiwai.openramble.SpeedTest
 *     adb shell am instrument -w -e only cold    is.waiwai.dictation.dev.test/com.waiwai.openramble.SpeedTest
 *     adb shell am instrument -w -e only place   is.waiwai.dictation.dev.test/com.waiwai.openramble.SpeedTest
 *     adb shell am instrument -w                 is.waiwai.dictation.dev.test/com.waiwai.openramble.SpeedTest
 *
 * With `take,stuck` it also says what the main thread was at while it was busy with one thing for longest,
 * and what the thread that draws spent its time with.
 */
class SpeedTest : Instrumentation() {
    private var only: Set<String> = emptySet()
    private lateinit var app: OpenRambleApp
    private var startedMs = 0.0

    @Volatile
    private var activity: Activity? = null
    private val microphone = MadeUpMicrophone()
    private val automation: UiAutomation by lazy {
        // With accessibility on, the app would also tell a screen reader about every picture.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) getUiAutomation(UiAutomation.FLAG_DONT_USE_ACCESSIBILITY) else uiAutomation
    }

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        only = arguments?.getString("only")?.split(',')?.toSet().orEmpty()
        start()
    }

    override fun callApplicationOnCreate(app: Application) {
        check(app.packageName.endsWith(".dev")) { "only in the test build" }
        val began = System.nanoTime()
        super.callApplicationOnCreate(app)
        startedMs = msSince(began)
        this.app = app as OpenRambleApp
    }

    override fun onStart() {
        val failure = runCatching(::walk).exceptionOrNull()
        if (failure != null) say("SPEED failed: ${Log.getStackTraceString(failure)}")
        finish(if (failure == null) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle())
    }

    private fun walk() {
        waitForIdleSync()
        if ("fill" in only) return fill()
        // The list is still being read when the page opens, as it is when a person opens the app.
        runOnMainSync(::pretend)
        open()
        check(library().all(::isMadeUp)) { "this phone has dictations that somebody spoke" }
        grant(Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) grant(Manifest.permission.POST_NOTIFICATIONS)

        if (asked("scroll")) scroll()
        if (asked("search")) search()
        if (asked("take") || asked("play")) take()
        if (asked("record")) record()
        if (asked("settings")) page("settings", string(R.string.settings_title))
        if (asked("numbers")) page("numbers", string(R.string.stats_title))
        if (asked("keyboard")) keyboard()
        if ("place" in only) place()
    }

    private fun asked(name: String) = only.isEmpty() || name in only

    // ---- The library ----------------------------------------------------------------

    private fun library(): List<Take> {
        val store = app.container.takeStore
        val end = SystemClock.uptimeMillis() + 60_000
        while (!store.ready.value && SystemClock.uptimeMillis() < end) Thread.sleep(20)
        return store.takes.value
    }

    private fun isMadeUp(take: Take) = take.id.startsWith(MadeUpLibrary.IDS)

    private fun fill() {
        check(library().all(::isMadeUp)) { "this phone has dictations that somebody spoke" }
        AppSettings(app).setOnboardingCompleted(true)
        AppSettings(app).setKeepDictations(KeepDictations.FOREVER)
        app.getSharedPreferences("openramble_settings", Context.MODE_PRIVATE).edit().commit()
        val folder = File(app.filesDir, "takes").apply { mkdirs() }
        // An hour of silence that takes no room.
        val sound = File(folder, "${MadeUpLibrary.LONG_TAKE}.wav")
        RandomAccessFile(sound, "rw").use {
            it.write(WavFile.buildHeader(HOUR_BYTES))
            it.setLength(WavFile.HEADER_BYTES + HOUR_BYTES)
        }
        val takes = MadeUpLibrary.takes().map { if (it.id == MadeUpLibrary.LONG_TAKE) it.copy(audioFileName = sound.name) else it }
        val json = Json { encodeDefaults = true }
        File(folder, "takes.json").writeText(json.encodeToString(ListSerializer(Take.serializer()), takes))
        say("SPEED fill takes=${takes.size} words=${takes.sumOf { it.words.size }}")
    }

    /** The model is there, though there is none, and the microphone hears what this test makes up. */
    private fun pretend() {
        val container = app.container
        (held(AppContainer::class.java, container, "startup") as Job).cancel()
        @Suppress("UNCHECKED_CAST")
        val phase = held(container.modelSetup.javaClass, container.modelSetup, "_phase") as MutableStateFlow<ModelPhase>
        phase.value = ModelPhase.Ready(File(app.filesDir, "made-up"))
        val dictation = DictationController(
            context = app,
            scope = container.scope,
            store = container.takeStore,
            wordBook = container.wordBook,
            settings = container.settings,
            engine = object : SpeechEngine() { override val isReady = true },
            statsStore = container.statsStore,
            recorder = microphone,
        )
        AppContainer::class.java.getDeclaredField("dictation").apply { isAccessible = true }.set(container, dictation)
    }

    private fun held(type: Class<*>, holder: Any, name: String): Any? =
        type.getDeclaredField(name).apply { isAccessible = true }.get(holder)

    private class MadeUpMicrophone : AudioRecorder() {
        private var file: File? = null
        private var began = 0L
        private val loud = AudioRecorder::class.java.getDeclaredField("currentLevel").apply { isAccessible = true }

        @Volatile
        override var isRecording = false
        override val durationSeconds get() = (SystemClock.uptimeMillis() - began) / 1000.0

        override fun start(destination: File, append: Boolean, onFrame: ((FloatArray) -> Unit)?) {
            WavFile.writePcm16(destination, ShortArray(WavFile.SAMPLE_RATE))
            file = destination
            began = SystemClock.uptimeMillis()
            isRecording = true
        }

        override fun stop(): Pair<File?, Double> {
            isRecording = false
            return file to durationSeconds
        }

        fun hears(level: Float) = loud.setFloat(this, level)
    }

    // ---- What a person does ---------------------------------------------------------

    /** The app begins, and shows the first words of History. */
    private fun open() {
        val shown = CountDownLatch(1)
        val began = System.nanoTime()
        var ms = 0.0
        app.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(created: Activity, state: Bundle?) {
                activity = created
                watch.follow(created.window)
                everyPicture {
                    val there = node(::isLongTake) != null
                    if (there) whenDrawn(created.window.decorView) {
                        ms = msSince(began)
                        shown.countDown()
                    }
                    !there
                }
            }

            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        })
        measure("cold", { "app_ms=${startedMs.short()} first_list_ms=${ms.short()} both_ms=${(startedMs + ms).short()}" }) {
            app.startActivity(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            check(shown.await(60, TimeUnit.SECONDS)) { "the first list did not come: run it with `-e only fill` first" }
        }
    }

    private fun scroll() = measure("history-scroll") {
        repeat(10) { fling(up = true) }
        repeat(10) { fling(up = false) }
    }

    private fun search() {
        tap(string(R.string.action_search))
        Thread.sleep(1_000)
        measure("search-typing") {
            // What is typed is found in very many takes, then in few, then in many again.
            for (letter in "garden window") {
                sendStringSync(letter.toString())
                Thread.sleep(180)
            }
            repeat(7) {
                sendKeyDownUpSync(KeyEvent.KEYCODE_DEL)
                Thread.sleep(180)
            }
            Thread.sleep(500)
        }
        tap(string(R.string.home_close_search))
        Thread.sleep(500)
    }

    private fun take() {
        // What the graphics chip meets for the first time is slower than what it knows.
        for (name in listOf("take-open", "take-open-again")) openTake(name)
        if (asked("play")) {
            measure("take-play") {
                tap(string(R.string.action_play))
                Thread.sleep(6_000)
            }
            measure("take-play-scroll") {
                repeat(4) { fling(up = true) }
                repeat(4) { fling(up = false) }
            }
        }
        back()
    }

    private fun openTake(name: String) {
        if (name != "take-open") back()
        backToTheTop()
        var ms = 0.0
        measure(name, { "first_words_ms=${ms.short()}" }) {
            val shown = CountDownLatch(1)
            val began = System.nanoTime()
            tapNode("the long take", ::isLongTake)
            val play = string(R.string.action_play)
            runOnMainSync {
                everyPicture {
                    val there = node { names(it).contains(play) } != null && node(::isLongTake)?.let(::isLaidOut) == true
                    if (there) whenDrawn(window.decorView) {
                        ms = msSince(began)
                        shown.countDown()
                    }
                    !there
                }
            }
            check(shown.await(60, TimeUnit.SECONDS)) { "the long take did not open" }
            Thread.sleep(1_500)
        }
    }

    /** A long dictation is read as a list, the phone is turned, and the page stands where it stood. */
    private fun place() {
        backToTheTop()
        tapNode("the long take", ::isLongTake)
        Thread.sleep(3_000)
        tap(string(R.string.shape_title))
        Thread.sleep(500)
        tap(string(R.string.shape_bullets))
        val whole = whenRead { it > 0 }.second
        repeat(4) { fling(up = true) }
        val read = whenRead { it > 0 }.first
        check(read > 0) { "the page did not move" }
        val old = activity
        runOnMainSync { activity!!.recreate() }
        val end = SystemClock.uptimeMillis() + 20_000
        while (activity === old && SystemClock.uptimeMillis() < end) Thread.sleep(20)
        val again = whenRead { it == whole }
        say("SPEED place stood=$read stands=${again.first} of=${again.second}")
        check(abs(read - again.first) < 2) { "the page stood at $read and stands at ${again.first}" }
        back()
    }

    /** Where the page is and how far it goes, once all its words are there and it is as long as [isWhole] says. */
    private fun whenRead(isWhole: (Int) -> Boolean): Pair<Int, Int> {
        val end = SystemClock.uptimeMillis() + 30_000
        var before = -1 to -1
        while (true) {
            check(SystemClock.uptimeMillis() < end) { "the page is not whole: $before" }
            var now = -1 to -1
            runOnMainSync {
                node { it.config.getOrNull(SemanticsProperties.VerticalScrollAxisRange) != null }
                    ?.config?.get(SemanticsProperties.VerticalScrollAxisRange)
                    ?.let { now = it.value().toInt() to it.maxValue().toInt() }
            }
            // Longer than any text: some of it is still to come.
            if (now == before && now.second < 1_000_000 && isWhole(now.second)) return now
            before = now
            Thread.sleep(300)
        }
    }

    private fun record() {
        backToTheTop()
        val dictation = app.container.dictation
        @Suppress("UNCHECKED_CAST")
        val ui = held(DictationController::class.java, dictation, "_ui") as MutableStateFlow<DictationUiState>
        runOnMainSync { dictation.startRecording() }
        Thread.sleep(1_500)
        measure("record") {
            val said = StringBuilder()
            repeat(200) { step ->
                microphone.hears(abs(sin(step * 0.7f)) * 0.8f)
                if (step % 40 == 0) {
                    said.append("and these words were never said by anyone at all ")
                    runOnMainSync { ui.value = ui.value.copy(liveDraft = said.toString()) }
                }
                Thread.sleep(50)
            }
        }
        runOnMainSync { dictation.discardRecording() }
        Thread.sleep(6_000)
    }

    /** Opens a page, reads down and up, and goes back. */
    private fun page(name: String, label: String) {
        backToTheTop()
        measure(name) {
            tap(label)
            Thread.sleep(1_200)
            repeat(3) { fling(up = true) }
            repeat(3) { fling(up = false) }
        }
        back()
    }

    private fun keyboard() {
        backToTheTop()
        val id = "${app.packageName}/${OpenRambleImeService::class.java.name}"
        val before = shell("settings get secure default_input_method").trim()
        shell("settings put secure show_ime_with_hard_keyboard 1")
        shell("ime enable $id")
        var ms = 0.0
        measure("keyboard-first", { "keys_ms=${ms.short()}" }) {
            shell("ime set $id")
            Thread.sleep(1_500)
            val shown = CountDownLatch(1)
            val began = System.nanoTime()
            tap(string(R.string.action_search))
            runOnMainSync {
                everyPicture {
                    val keys = WindowInspector.getGlobalWindowViews().firstOrNull {
                        (it.layoutParams as? WindowManager.LayoutParams)?.type == WindowManager.LayoutParams.TYPE_INPUT_METHOD &&
                            it.isShown && it.width > 0
                    }
                    if (keys != null) whenDrawn(keys) {
                        ms = msSince(began)
                        shown.countDown()
                    }
                    keys == null
                }
            }
            check(shown.await(60, TimeUnit.SECONDS)) { "the keyboard did not come" }
            Thread.sleep(1_000)
        }
        if ('/' in before) shell("ime set $before")
    }

    // ---- Hands and eyes -------------------------------------------------------------

    private val window: Window get() = activity!!.window

    private fun string(id: Int): String = activity!!.getString(id)

    private fun shell(command: String): String =
        ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand(command)).use { it.readBytes().decodeToString() }

    private fun grant(permission: String) {
        shell("pm grant ${app.packageName} $permission")
    }

    private fun back() {
        sendKeyDownUpSync(KeyEvent.KEYCODE_BACK)
        Thread.sleep(800)
    }

    private fun backToTheTop() {
        Thread.sleep(300)
        repeat(3) { fling(up = false) }
    }

    private fun fling(up: Boolean) {
        val view = window.decorView
        val x = view.width * 0.4f
        val from = view.height * if (up) 0.68f else 0.3f
        val to = view.height * if (up) 0.3f else 0.68f
        val down = SystemClock.uptimeMillis()
        touch(MotionEvent.ACTION_DOWN, down, x, from)
        for (step in 1..12) {
            Thread.sleep(8)
            touch(MotionEvent.ACTION_MOVE, down, x, from + (to - from) * step / 12)
        }
        touch(MotionEvent.ACTION_UP, down, x, to)
        Thread.sleep(700)
    }

    private fun touch(action: Int, down: Long, x: Float, y: Float) {
        val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, x, y, 0)
        event.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
        automation.injectInputEvent(event, false)
        event.recycle()
    }

    /** The button with this name, or the one that says so to a screen reader. */
    private fun tap(label: String) = tapNode(label) { node ->
        label in names(node) || node.config.getOrNull(SemanticsActions.OnClick)?.let { click ->
            click.label == label || node.config.getOrNull(SemanticsProperties.Text).orEmpty().any { it.text == label }
        } == true
    }

    private fun names(node: SemanticsNode): List<String> = node.config.getOrNull(SemanticsProperties.ContentDescription).orEmpty()

    private fun isLaidOut(node: SemanticsNode): Boolean =
        node.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(mutableListOf()) == true

    private fun tapNode(name: String, isIt: (SemanticsNode) -> Boolean) {
        val end = SystemClock.uptimeMillis() + 20_000
        var place: Rect? = null
        while (place == null) {
            check(SystemClock.uptimeMillis() < end) { "there is no \"$name\" on the screen" }
            runOnMainSync {
                node(isIt)?.let { found ->
                    val bounds = found.boundsInWindow
                    place = Rect(bounds.left.toInt(), bounds.top.toInt(), bounds.right.toInt(), bounds.bottom.toInt())
                }
            }
            if (place == null) Thread.sleep(50)
        }
        val down = SystemClock.uptimeMillis()
        touch(MotionEvent.ACTION_DOWN, down, place!!.exactCenterX(), place!!.exactCenterY())
        Thread.sleep(40)
        touch(MotionEvent.ACTION_UP, down, place!!.exactCenterX(), place!!.exactCenterY())
    }

    private fun isLongTake(node: SemanticsNode): Boolean =
        node.config.getOrNull(SemanticsProperties.Text).orEmpty().any { it.text.startsWith(MadeUpLibrary.FIRST_WORDS) }

    /** On the main thread. The last window that is open is asked first. */
    private fun node(isIt: (SemanticsNode) -> Boolean): SemanticsNode? =
        WindowInspector.getGlobalWindowViews().asReversed().firstNotNullOfOrNull { root ->
            composed(root)?.semanticsOwner?.getAllSemanticsNodes(mergingEnabled = true)?.firstOrNull(isIt)
        }

    private fun composed(view: View): RootForTest? = when (view) {
        is RootForTest -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { composed(view.getChildAt(it)) }
        else -> null
    }

    /** Asks [more] before every picture until it has seen enough. */
    private fun everyPicture(more: () -> Boolean) {
        Choreographer.getInstance().postFrameCallback { if (more()) everyPicture(more) }
    }

    private fun whenDrawn(view: View, then: () -> Unit) {
        view.viewTreeObserver.registerFrameCommitCallback(then)
        view.invalidate()
    }

    // ---- The clock ------------------------------------------------------------------

    private val watch = Watch()

    /** How long every picture took, and the longest that the main thread was busy with one thing. */
    private class Watch : Window.OnFrameMetricsAvailableListener, Printer {
        private val thread = HandlerThread("speed").apply { start() }
        private val whole = ArrayList<Double>()
        private val ours = ArrayList<Double>()
        private var slowest = emptyList<Double>()
        private var missed = 0
        private var longest = 0L

        /** When the main thread began what it does now, or 0 while it waits for something to do. */
        @Volatile
        private var began = 0L

        /** Where the main thread was, looked at again and again, while it was busy with one thing for longest. */
        private var stuck = emptyList<String>()
        private var collected = emptyList<Long>()

        init {
            Thread(::lookWhereItIsStuck, "speed-stuck").apply { isDaemon = true }.start()
        }

        private fun lookWhereItIsStuck() {
            val main = Looper.getMainLooper().thread
            var thing = 0L
            var seen = emptyList<String>()
            while (true) {
                Thread.sleep(20)
                val now = began
                if (now == 0L || System.nanoTime() - now < STUCK_NS) continue
                val place = main.stackTrace.take(45).joinToString(" < ", "${main.state} ") {
                    "${it.className.substringAfterLast('.')}.${it.methodName}:${it.lineNumber}"
                }
                seen = if (now == thing) seen + place else listOf(place)
                thing = now
                synchronized(this) { if (seen.size > stuck.size) stuck = seen }
            }
        }

        /** The places where it was seen most often, and how often and how long the app waited for room in its memory. */
        fun stuckAt(): List<String> = synchronized(this) {
            val waited = garbage().zip(collected) { now, then -> now - then }
            listOf("collected ${waited[0]} times, waited ${waited[1]} times and ${waited[2]} ms for it") +
                stuck.groupingBy { it }.eachCount().entries.sortedByDescending { it.value }.take(4)
                    .map { "${it.value} of ${stuck.size}: ${it.key}" }
        }

        private fun garbage() = listOf("art.gc.gc-count", "art.gc.blocking-gc-count", "art.gc.blocking-gc-time")
            .map { Debug.getRuntimeStat(it)?.toLongOrNull() ?: 0 }

        fun follow(window: Window) = window.addOnFrameMetricsAvailableListener(this, Handler(thread.looper))

        override fun onFrameMetricsAvailable(window: Window, metrics: FrameMetrics, dropped: Int) = synchronized(this) {
            val ms = metrics.getMetric(FrameMetrics.TOTAL_DURATION) / 1e6
            if (ms > (whole.maxOrNull() ?: 0.0)) slowest = PARTS.map { metrics.getMetric(it) / 1e6 }
            whole += ms
            // What the app itself did for the picture, without the graphics chip, which an emulator does not have.
            ours += OURS.sumOf { metrics.getMetric(it) } / 1e6
            missed += dropped
        }

        override fun println(line: String) {
            val now = System.nanoTime()
            if (line.startsWith(">")) {
                began = now
            } else if (began != 0L) {
                synchronized(this) { longest = maxOf(longest, now - began) }
                began = 0L
            }
        }

        fun begin() = synchronized(this) {
            whole.clear()
            ours.clear()
            slowest = emptyList()
            missed = 0
            longest = 0L
            stuck = emptyList()
            collected = garbage()
        }

        fun summary(): String = synchronized(this) {
            "frames=${whole.size} median_ms=${whole.at(0.5)} p90_ms=${whole.at(0.9)} p99_ms=${whole.at(0.99)} " +
                "over16=${whole.count { it > 16.67 }} app_median_ms=${ours.at(0.5)} app_p90_ms=${ours.at(0.9)} " +
                "app_p99_ms=${ours.at(0.99)} app_over16=${ours.count { it > 16.67 }} missed=$missed longest_main_ms=${(longest / 1e6).short()} " +
                "slowest=${slowest.joinToString("/") { it.short() }}"
        }

        private fun List<Double>.at(part: Double): String = if (isEmpty()) "-" else sorted()[((size - 1) * part).toInt()].short()

        private companion object {
            val OURS = intArrayOf(
                FrameMetrics.INPUT_HANDLING_DURATION,
                FrameMetrics.ANIMATION_DURATION,
                FrameMetrics.LAYOUT_MEASURE_DURATION,
                FrameMetrics.DRAW_DURATION,
            )

            const val STUCK_NS = 60_000_000L

            /** Where the slowest picture was slow: waiting, the four of [OURS], and the thread of the graphics chip. */
            val PARTS = intArrayOf(FrameMetrics.UNKNOWN_DELAY_DURATION) + OURS +
                intArrayOf(FrameMetrics.SYNC_DURATION, FrameMetrics.COMMAND_ISSUE_DURATION, FrameMetrics.SWAP_BUFFERS_DURATION)
        }
    }

    private fun measure(name: String, more: () -> String = { "" }, what: () -> Unit) {
        runOnMainSync { Looper.getMainLooper().setMessageLogging(watch) }
        if ("stuck" in only) shell("atrace --async_start -b 16384 gfx view")
        watch.begin()
        what()
        Thread.sleep(200)
        val summary = watch.summary()
        runOnMainSync { Looper.getMainLooper().setMessageLogging(null) }
        say("SPEED $name $summary ${more()}".trimEnd())
        if ("stuck" in only) (watch.stuckAt() + drawing(shell("atrace --async_stop"))).forEach { say("SPEED stuck $name, $it") }
    }

    /** What the thread that draws was at, by Android's own trace: how long in all, how often and how long at most. */
    private fun drawing(trace: String): List<String> {
        class Slice(val what: String, val began: Double, var inside: Double = 0.0)
        val open = ArrayList<Slice>()
        val spent = HashMap<String, ArrayList<Double>>()
        val mark = Regex("""^\s*RenderThread-\d+ .*?([\d.]+): tracing_mark_write: ([BE])(?:\|${Process.myPid()}(?:\|(.*))?)?$""")
        for (line in trace.lineSequence()) {
            val (at, kind, what) = mark.find(line)?.destructured ?: continue
            val ms = at.toDouble() * 1_000
            if (kind == "B") {
                open += Slice(what.replace(Regex("\\d+"), "#").take(60), ms)
            } else if (open.isNotEmpty()) {
                val slice = open.removeAt(open.lastIndex)
                spent.getOrPut(slice.what) { ArrayList() } += ms - slice.began - slice.inside
                open.lastOrNull()?.let { it.inside += ms - slice.began }
            }
        }
        val most = spent.entries.sortedByDescending { it.value.sum() }.take(12)
        return listOf("drew: ${trace.length} letters of trace") +
            most.map { (what, all) -> "drew: ${all.sum().short()} ms in ${all.size} times, at most ${all.max().short()}: $what" }
    }

    private fun say(line: String) {
        Log.i("SPEED", line)
        sendStatus(0, Bundle().apply { putString(REPORT_KEY_STREAMRESULT, "$line\n") })
    }

    private companion object {
        const val HOUR_BYTES = 3_600L * WavFile.SAMPLE_RATE * 2

        fun msSince(began: Long) = (System.nanoTime() - began) / 1e6
        fun Double.short() = "%.1f".format(java.util.Locale.ROOT, this)
    }
}
