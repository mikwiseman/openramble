package com.waiwai.openramble.engine

import com.waiwai.openramble.model.ThinkingPauses
import com.waiwai.openramble.model.VoiceEmbedder
import com.waiwai.openramble.model.VoiceLockGate
import com.waiwai.openramble.model.VoiceLockMath
import com.waiwai.openramble.model.VoiceSimilarity
import com.waiwai.openramble.model.VoiceSpeakerScan
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.io.FileInputStream
import java.nio.channels.FileChannel

@Serializable
data class NativeTimedWord(
    val text: String,
    val t0Ms: Long,
    val t1Ms: Long,
)

@Serializable
data class RecognizeResult(
    val status: String,
    val text: String = "",
    val words: List<NativeTimedWord> = emptyList(),
    val kernels: String = "",
    val threads: Int = 0,
    val melMs: Double = 0.0,
    val encodeMs: Double = 0.0,
    val decodeMs: Double = 0.0,
    val usedSpeakerConditioning: Boolean = false,
    val error: String? = null,
)

@Serializable
data class PipelineReplacementInput(
    val id: String = "",
    val spoken: String,
    val written: String,
    val inflects: Boolean = true,
    val noAcousticBoost: Boolean = false,
    val allowsPhoneticMatching: Boolean = true,
)

@Serializable
data class PipelineSnippetInput(
    val id: String = "",
    val trigger: String,
    val expansion: String,
)

@Serializable
data class PipelineConfigInput(
    val replacements: List<PipelineReplacementInput> = emptyList(),
    val snippets: List<PipelineSnippetInput> = emptyList(),
    val words: List<NativeTimedWord> = emptyList(),
    val includeStarter: Boolean = true,
    val proseMode: Boolean = true,
    val spokenCorrections: Boolean = true,
    val allowPressReturn: Boolean = false,
    val toneProfile: String? = null,
    /** What [NativeBridge.ownNames] found. */
    val ownNames: List<String> = emptyList(),
)

@Serializable
data class PipelineResult(
    val text: String,
    val trailingCommand: String? = null,
)

object NativeBridge {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    @Volatile
    private var loaded = false

    fun ensureLoaded() {
        if (!loaded) {
            synchronized(this) {
                if (!loaded) {
                    System.loadLibrary("openramble_android")
                    loaded = true
                }
            }
        }
    }

    external fun nativeEngineVersion(): String
    external fun nativeProcessorKernels(): String
    external fun nativeOpen(modelPath: String, threads: Int): Long
    external fun nativeClose(handle: Long)
    external fun nativeAbort(handle: Long)
    external fun nativeClearAbort(handle: Long)
    external fun nativeSetVocabulary(handle: Long, terms: Array<String>)
    external fun nativeSetTaught(handle: Long, wordsJson: String)
    external fun nativeSetCut(handle: Long, before: Boolean, after: Boolean)
    external fun nativeSetLanguages(handle: Long, codes: Array<String>)
    external fun nativeSetActiveThreads(handle: Long, threads: Int)
    external fun nativeTrim(handle: Long)
    external fun nativeHasSpeakerCond(handle: Long): Boolean
    external fun nativeRecognize(handle: Long, samples: FloatArray, marks: Boolean, fromMicrophone: Boolean): String
    external fun nativeRecognizeWithSpeakerCond(
        handle: Long,
        samples: FloatArray,
        ownerEmbedding: FloatArray,
        fddt: FloatArray,
    ): String
    external fun nativeHasSpeechAfter(handle: Long, samples: FloatArray, cut: Int): Boolean
    external fun nativeIsQuietAfter(handle: Long, samples: FloatArray, cut: Int): Boolean
    external fun nativeProcessText(rawText: String, configJson: String): String
    external fun nativeOwnNames(takesJson: String): String
    external fun nativeSegmenterCreate(sampleRate: Int): Long
    external fun nativeSegmenterObserve(handle: Long, peak: Float, count: Int): Long
    external fun nativeSegmenterReset(handle: Long)
    external fun nativeSegmenterClose(handle: Long)
    external fun nativePausesCreate(): Long
    external fun nativePausesHear(handle: Long, wordsJson: String, samples: FloatArray, base: Int, isKept: Boolean)
    external fun nativePausesNext(handle: Long): FloatArray?
    external fun nativePausesHeard(handle: Long, wordsJson: String?)
    external fun nativePausesSettled(handle: Long, text: String, wordsJson: String): String?
    external fun nativePausesClose(handle: Long)
    external fun nativeLoudnessCreate(): Long
    external fun nativeLoudnessAdd(handle: Long, samples: FloatArray)
    external fun nativeLoudnessGain(handle: Long): Float
    external fun nativeLoudnessPieceEnds(handle: Long): IntArray
    external fun nativeLoudnessClose(handle: Long)
    external fun nativeQuietGain(samples: FloatArray): Float
    external fun nativeRaise(samples: FloatArray, gain: Float)
    external fun nativeTailStart(totalSamples: Int, segmentCounts: IntArray, minTailSamples: Int): IntArray
    external fun nativeSpeakerOpen(modelPath: String, threads: Int): Long
    external fun nativeSpeakerClose(handle: Long)
    external fun nativeSpeakerEmbed(handle: Long, samples: FloatArray): FloatArray?
    external fun nativeSpeakerScan(handle: Long, samples: FloatArray, ownerEmbedding: FloatArray): FloatArray?
    external fun nativeSpeakerBuildFddt(handle: Long, samples: FloatArray, ownerEmbedding: FloatArray): FloatArray?
    external fun nativeShape(text: String, recipe: String): String
    external fun nativeFindJson(documentsJson: String, query: String): String
    external fun nativeDevicesOpen(bookJson: String, name: String): Long
    external fun nativeDevicesTell(handle: Long, eventJson: String, hereJson: String): String
    external fun nativeDevicesClose(handle: Long)

    fun openDevices(book: String, name: String): Long {
        ensureLoaded()
        return nativeDevicesOpen(book, name)
    }

    fun tellDevices(handle: Long, event: String, here: String): String = nativeDevicesTell(handle, event, here)

    fun closeDevices(handle: Long) = nativeDevicesClose(handle)

    fun engineVersion(): String {
        ensureLoaded()
        return nativeEngineVersion()
    }

    fun processorKernels(): String {
        ensureLoaded()
        return nativeProcessorKernels()
    }

    fun processText(rawText: String, config: PipelineConfigInput): PipelineResult {
        ensureLoaded()
        val out = nativeProcessText(rawText, asJson(config))
        return json.decodeFromString(out)
    }

    fun asJson(config: PipelineConfigInput): String = json.encodeToString(config)

    /** The names in earlier dictations, newest first, spelled as Ramble already wrote them. */
    fun ownNames(takes: List<String>): List<String> {
        ensureLoaded()
        return json.decodeFromString(nativeOwnNames(json.encodeToString(takes)))
    }

    fun decodeRecognizeResult(rawJson: String): RecognizeResult =
        json.decodeFromString(rawJson)

    /**
     * What a dictation is multiplied by for the engine alone: 1 unless the
     * voice is quiet and the room quieter still. Voice Lock and the saved
     * recording get the sound as the microphone heard it.
     */
    fun quietGain(samples: FloatArray): Float {
        ensureLoaded()
        return nativeQuietGain(samples)
    }

    /** Raises a piece of a dictation, in place, by [quietGain] of the whole. */
    fun raise(samples: FloatArray, gain: Float) {
        if (gain > 1f) nativeRaise(samples, gain)
    }

    fun tailStart(totalSamples: Int, segmentCounts: IntArray, minTailSamples: Int): Pair<Int, Int> {
        ensureLoaded()
        val pair = nativeTailStart(totalSamples, segmentCounts, minTailSamples)
        return if (pair.size >= 2) pair[0] to pair[1] else segmentCounts.size to totalSamples
    }

    /** The words of [text] in the shape [recipe], by the rules every app shares. */
    fun shape(text: String, recipe: String): String {
        ensureLoaded()
        return nativeShape(text, recipe)
    }

    /** Everything that was said, searched by the rules every app shares. */
    fun findJson(documentsJson: String, query: String): String {
        ensureLoaded()
        return nativeFindJson(documentsJson, query)
    }

}

/** What a pause in a recording means. In the order in which the native library counts them. */
enum class Pause {
    /** It was long enough to end a phrase. */
    PHRASE_ENDS,

    /** The recording may end here, so everything that waits can be recognized already. */
    MAY_BE_THE_END,

    /** It did not: somebody speaks again. */
    GOES_ON,
}

/** What was decided, about the first [samples] of those that wait for a phrase. */
data class Decision(val pause: Pause, val samples: Int)

/**
 * Pause-only speech segmenter backed directly by `core/ramble-core` over JNI,
 * guaranteeing identical boundary rules across Mac, Windows, Linux, and Android.
 */
class NativeSpeechSegmenter(sampleRate: Int = 16_000) : AutoCloseable {
    private var handle: Long = 0L

    init {
        NativeBridge.ensureLoaded()
        handle = NativeBridge.nativeSegmenterCreate(sampleRate)
    }

    /** Hears how loud a frame is and how long, and says what that decides, if anything. */
    fun observe(peak: Float, count: Int): Decision? {
        val h = handle
        if (h == 0L) return null
        val packed = NativeBridge.nativeSegmenterObserve(h, peak, count)
        val pause = Pause.entries.getOrNull((packed ushr 32).toInt() - 1) ?: return null
        return Decision(pause, packed.toInt())
    }

    fun reset() {
        val h = handle
        if (h != 0L) NativeBridge.nativeSegmenterReset(h)
    }

    override fun close() {
        val h = handle
        if (h != 0L) {
            handle = 0L
            NativeBridge.nativeSegmenterClose(h)
        }
    }
}

@Serializable
private data class SettledPauses(val text: String, val words: List<NativeTimedWord>)

/** [ThinkingPauses] by the rule every platform shares. Once it is closed it has nothing to say. */
internal class NativeThinkingPauses : ThinkingPauses {
    private var handle: Long

    init {
        NativeBridge.ensureLoaded()
        handle = NativeBridge.nativePausesCreate()
    }

    @Synchronized
    override fun hear(words: List<NativeTimedWord>, samples: FloatArray, base: Int, isKept: Boolean) {
        if (handle != 0L) NativeBridge.nativePausesHear(handle, Json.encodeToString(words), samples, base, isKept)
    }

    @Synchronized
    override fun next(): FloatArray? = if (handle == 0L) null else NativeBridge.nativePausesNext(handle)

    @Synchronized
    override fun heard(words: List<NativeTimedWord>?) {
        if (handle != 0L) NativeBridge.nativePausesHeard(handle, words?.let { Json.encodeToString(it) })
    }

    @Synchronized
    override fun settled(text: String, words: List<NativeTimedWord>): Pair<String, List<NativeTimedWord>>? {
        if (handle == 0L) return null
        val json = NativeBridge.nativePausesSettled(handle, text, Json.encodeToString(words)) ?: return null
        return Json.decodeFromString<SettledPauses>(json).let { it.text to it.words }
    }

    @Synchronized
    override fun close() {
        if (handle != 0L) NativeBridge.nativePausesClose(handle)
        handle = 0L
    }
}

/** How loud a recording is, heard a stretch at a time, so that its length does not matter. One answer ends it. */
class NativeLoudness : AutoCloseable {
    private var handle: Long

    init {
        NativeBridge.ensureLoaded()
        handle = NativeBridge.nativeLoudnessCreate()
    }

    private fun takeHandle(): Long = handle.also {
        check(it != 0L) { "the listening is over" }
        handle = 0L
    }

    fun add(samples: FloatArray) {
        check(handle != 0L) { "the listening is over" }
        NativeBridge.nativeLoudnessAdd(handle, samples)
    }

    /** [NativeBridge.quietGain] of everything heard. */
    fun quietGain(): Float = NativeBridge.nativeLoudnessGain(takeHandle())

    /** Where each piece ends, by the rule every platform cuts by: at a pause, at most 30 s apart. */
    fun pieceEnds(): IntArray = NativeBridge.nativeLoudnessPieceEnds(takeHandle())

    override fun close() {
        if (handle != 0L) NativeBridge.nativeLoudnessClose(takeHandle())
    }
}

/**
 * Something the engine is asked for that can be called off, also while it waits for its turn.
 * A taught phrase can continue across either cut in a longer recording.
 */
open class EngineWork(internal val cutBefore: Boolean = false, internal val cutAfter: Boolean = false) {
    @Volatile
    internal var isOver = false
}

/** Whose recognition runs now, so that ending one recording never cuts another one's words short. */
internal class RunningWork {
    private var owner: Any? = null

    /** Whether it may begin: what was called off before its turn came may not. */
    @Synchronized
    fun begin(owner: Any?, clearAbort: () -> Unit): Boolean {
        if ((owner as? EngineWork)?.isOver == true) return false
        this.owner = owner
        clearAbort()
        return true
    }

    @Synchronized
    fun end() {
        owner = null
    }

    @Synchronized
    fun abort(owner: Any, abort: () -> Unit) {
        if (this.owner === owner) abort()
    }
}

/**
 * Thread-safe owner of one loaded OpenRamble C recognition engine handle.
 *
 * A single model stays memory-mapped and shared by the main app and the voice
 * keyboard IME; only one recognition runs at a time, and `abort()` can safely
 * interrupt an in-flight run from any thread.
 */
open class SpeechEngine {
    private val mutex = Mutex()

    @Volatile
    private var handle: Long = 0L

    @Volatile
    private var openedPath: String? = null

    @Volatile
    var lastKernels: String = ""
        private set

    @Volatile
    var hasSpeakerCond: Boolean = false
        private set

    open val isReady: Boolean
        get() = handle != 0L

    suspend fun open(modelFile: File, threads: Int = 0) = withContext(Dispatchers.Default) {
        mutex.withLock {
            val path = modelFile.absolutePath
            if (handle != 0L && openedPath == path) return@withLock
            if (handle != 0L) {
                NativeBridge.nativeClose(handle)
                handle = 0L
                openedPath = null
                hasSpeakerCond = false
            }
            NativeBridge.ensureLoaded()
            lastKernels = NativeBridge.nativeProcessorKernels()
            val newHandle = NativeBridge.nativeOpen(path, threads)
            if (newHandle == 0L) {
                error("Could not open voice model.")
            }
            handle = newHandle
            openedPath = path
            hasSpeakerCond = NativeBridge.nativeHasSpeakerCond(newHandle)
        }
    }

    /**
     * Reads the whole model into memory, on a thread where nobody waits. Opening only maps the file, and Android
     * takes that memory from an app that rests, so without this the words wait for the storage when a recording
     * ends. A file that is in memory costs a few milliseconds. The engine is free meanwhile.
     */
    open suspend fun wake() = withContext(Dispatchers.IO) {
        val path = openedPath ?: return@withContext
        // It is only sooner: the engine itself says what is wrong with a file.
        runCatching {
            FileInputStream(path).channel.use { it.map(FileChannel.MapMode.READ_ONLY, 0, it.size()).load() }
        }
        Unit
    }

    suspend fun setVocabulary(terms: List<String>) = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h != 0L) {
                NativeBridge.nativeSetVocabulary(h, terms.toTypedArray())
            }
        }
    }

    /**
     * What the person's own words and snippets look for in the text. The engine leaves such places as it hears them:
     * whoever taught "клод" for "Claude" would get "cloud" otherwise, and their entry would not find it.
     */
    suspend fun setTaught(
        replacements: List<PipelineReplacementInput>,
        snippets: List<PipelineSnippetInput>,
        ownNames: List<String>,
    ) = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h != 0L) {
                val config = PipelineConfigInput(replacements, snippets, ownNames = ownNames)
                NativeBridge.nativeSetTaught(h, NativeBridge.asJson(config))
            }
        }
    }

    /**
     * The languages the person writes in, such as "en-US" and "ru". One to four words that came out in
     * somebody else's letters are read again in theirs. More words are what they were.
     */
    suspend fun setLanguages(tags: List<String>) = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h != 0L) {
                NativeBridge.nativeSetLanguages(h, tags.toTypedArray())
            }
        }
    }

    suspend fun setActiveThreads(threads: Int) = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h != 0L) {
                NativeBridge.nativeSetActiveThreads(h, threads)
            }
        }
    }

    suspend fun trim() = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h != 0L) {
                NativeBridge.nativeTrim(h)
            }
        }
    }

    private val running = RunningWork()

    /** Cuts the recognition that runs now short, if it runs for [owner]. Nobody else's words are touched. */
    open fun abortWorkOf(owner: Any) = running.abort(owner) {
        val h = handle
        if (h != 0L) NativeBridge.nativeAbort(h)
    }

    /** Ends [work] at once if it runs, and before it begins if it waits. */
    fun callOff(work: EngineWork) {
        work.isOver = true
        abortWorkOf(work)
    }

    /**
     * Whether nobody speaks in [samples] from [cut] on, by the rule of the Mac: what is quieter than a whisper is
     * the room, and where it could be a whisper the speech head of the model has to say that it is none. It knows
     * a voice by what comes before [cut]. Stricter than the Mac: nothing may stand out from the room either, because
     * the head misses most last words that are said softly.
     */
    open suspend fun isQuietAfter(samples: FloatArray, cut: Int): Boolean = withContext(Dispatchers.Default) {
        NativeBridge.ensureLoaded()
        // Most rooms are that quiet, and then nobody waits for the engine.
        if (NativeBridge.nativeIsQuietAfter(0L, samples, cut)) return@withContext true
        mutex.withLock {
            val h = handle
            if (h == 0L) return@withLock false
            running.begin(null) { NativeBridge.nativeClearAbort(h) }
            try {
                NativeBridge.nativeIsQuietAfter(h, samples, cut)
            } finally {
                running.end()
            }
        }
    }

    open suspend fun hasSpeechAfter(samples: FloatArray, cut: Int): Boolean = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h == 0L || !running.begin(null) { NativeBridge.nativeClearAbort(h) }) return@withLock false
            try {
                NativeBridge.nativeHasSpeechAfter(h, samples, cut)
            } finally {
                running.end()
            }
        }
    }

    /**
     * Without [marks], English that comes out bare gets no commas, full stops and capitals. That is for words
     * that are still being said: another look at every one of them would move the commas about.
     * Only speech [fromMicrophone] uses the person's keyboard languages. A file can hold anybody's voice.
     */
    open suspend fun recognize(
        samples: FloatArray,
        ownerEmbedding: FloatArray? = null,
        fddt: FloatArray? = null,
        owner: Any? = null,
        marks: Boolean = true,
        fromMicrophone: Boolean = true,
    ): RecognizeResult = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h == 0L) {
                return@withLock RecognizeResult(status = "error", error = "The voice model is not open.")
            }
            if (!running.begin(owner) { NativeBridge.nativeClearAbort(h) }) {
                return@withLock RecognizeResult(status = "aborted")
            }
            val raw = try {
                val work = owner as? EngineWork
                NativeBridge.nativeSetCut(h, work?.cutBefore == true, work?.cutAfter == true)
                if (fromMicrophone && hasSpeakerCond && ownerEmbedding != null &&
                    ownerEmbedding.size == VoiceLockGate.EMBEDDING_DIMENSION
                ) {
                    NativeBridge.nativeRecognizeWithSpeakerCond(
                        h,
                        samples,
                        ownerEmbedding,
                        fddt ?: FloatArray(0),
                    )
                } else {
                    NativeBridge.nativeRecognize(h, samples, marks, fromMicrophone)
                }
            } finally {
                running.end()
            }
            val parsed = NativeBridge.decodeRecognizeResult(raw)
            if (parsed.kernels.isNotEmpty()) {
                lastKernels = parsed.kernels
            }
            parsed
        }
    }

    suspend fun close() = withContext(Dispatchers.Default) {
        val h = handle
        if (h != 0L) {
            NativeBridge.nativeAbort(h)
        }
        mutex.withLock {
            val current = handle
            if (current != 0L) {
                handle = 0L
                openedPath = null
                hasSpeakerCond = false
                NativeBridge.nativeClose(current)
            }
        }
    }
}

/**
 * On-device variable-length WeSpeaker ResNet34-LM embedder and dense scanner
 * backed directly by OpenRamble's C11 `ore_speaker.c` over JNI.
 *
 * Strictly offline: discovers local `weight.bin` (exact 7,243,904 bytes),
 * verifies its pinned SHA-256 inside `ore_speaker_open` before loading, and
 * fails open cleanly (`null`) whenever weights are absent or corrupt.
 */
class NativeSpeakerEmbedder(
    private val modelsRoot: File,
) : VoiceEmbedder, AutoCloseable {
    private val lock = Any()
    private var handle: Long = 0L
    private var openedPath: String? = null
    private var rejectedPath: String? = null
    private var rejectedLastModified: Long = -1L

    fun modelFile(): File? {
        val direct = listOf(
            File(File(modelsRoot, "speaker"), "weight.bin"),
            File(modelsRoot, "speaker-diarization-coreml/wespeaker_v2.mlmodelc/weights/weight.bin"),
            File(modelsRoot, "wespeaker_v2.mlmodelc/weights/weight.bin"),
        )
        for (file in direct) {
            if (isValidWeightSize(file)) return file
        }
        val diarRoot = File(modelsRoot, "speaker-diarization-coreml")
        val subdirs = diarRoot.listFiles()?.filter { it.isDirectory }?.sortedBy { it.name }.orEmpty()
        for (dir in subdirs) {
            val directInRev = File(dir, "wespeaker_v2.mlmodelc/weights/weight.bin")
            if (isValidWeightSize(directInRev)) return directInRev
            val inEngineFolder = File(dir, "speaker-diarization/wespeaker_v2.mlmodelc/weights/weight.bin")
            if (isValidWeightSize(inEngineFolder)) return inEngineFolder
        }
        return null
    }

    override val isAvailable: Boolean
        get() {
            val file = modelFile() ?: return false
            val path = file.absolutePath
            val mtime = file.lastModified()
            return synchronized(lock) {
                when {
                    handle != 0L && openedPath == path -> true
                    rejectedPath == path && rejectedLastModified == mtime -> false
                    else -> true
                }
            }
        }

    override fun embed(samples: FloatArray): FloatArray? {
        if (samples.size < VoiceLockGate.MINIMUM_VOICE_EMBEDDING_SAMPLES) return null
        return synchronized(lock) {
            val h = ensureOpenLocked() ?: return@synchronized null
            val raw = runCatching { NativeBridge.nativeSpeakerEmbed(h, samples) }.getOrNull()
                ?: return@synchronized null
            if (raw.size != VoiceLockGate.EMBEDDING_DIMENSION) return@synchronized null
            VoiceLockMath.l2Normalize(raw)
        }
    }

    override fun scan(samples: FloatArray, voiceprint: FloatArray): VoiceSpeakerScan? {
        if (samples.size < VoiceLockGate.MINIMUM_VOICE_EMBEDDING_SAMPLES ||
            voiceprint.size != VoiceLockGate.EMBEDDING_DIMENSION
        ) {
            return null
        }
        val target = VoiceLockMath.l2Normalize(voiceprint) ?: return null
        return synchronized(lock) {
            val h = ensureOpenLocked() ?: return@synchronized null
            val packed = runCatching { NativeBridge.nativeSpeakerScan(h, samples, target) }.getOrNull()
                ?: return@synchronized null
            if (packed.size < 2 || !packed[0].isFinite()) return@synchronized null
            val steps = packed.copyOfRange(1, packed.size)
            if (!steps.all { it.isFinite() }) return@synchronized null
            VoiceSpeakerScan(wholeSimilarity = packed[0], stepSimilarities = steps)
        }
    }

    override fun buildFddt(samples: FloatArray, voiceprint: FloatArray): FloatArray? {
        if (samples.isEmpty() || voiceprint.size != VoiceLockGate.EMBEDDING_DIMENSION) {
            return null
        }
        val target = VoiceLockMath.l2Normalize(voiceprint) ?: return null
        return synchronized(lock) {
            val h = ensureOpenLocked() ?: return@synchronized null
            val raw = runCatching { NativeBridge.nativeSpeakerBuildFddt(h, samples, target) }.getOrNull()
                ?: return@synchronized null
            if (raw.size % 4 != 0 || !raw.all { it.isFinite() }) return@synchronized null
            raw
        }
    }

    override fun similarity(samples: FloatArray, voiceprint: FloatArray): VoiceSimilarity? {
        val scanned = scan(samples, voiceprint) ?: return null
        var maxSub = scanned.wholeSimilarity
        for (v in scanned.stepSimilarities) {
            if (v.isFinite() && v > maxSub) maxSub = v
        }
        return VoiceSimilarity(whole = scanned.wholeSimilarity, maxSubWindow = maxSub)
    }

    private fun ensureOpenLocked(): Long? {
        val file = modelFile() ?: return null
        val path = file.absolutePath
        if (handle != 0L && openedPath == path) return handle
        val mtime = file.lastModified()
        if (rejectedPath == path && rejectedLastModified == mtime) return null
        if (handle != 0L) {
            NativeBridge.nativeSpeakerClose(handle)
            handle = 0L
            openedPath = null
        }
        val opened = runCatching {
            NativeBridge.ensureLoaded()
            NativeBridge.nativeSpeakerOpen(path, 0)
        }.getOrDefault(0L)
        if (opened == 0L) {
            rejectedPath = path
            rejectedLastModified = mtime
            return null
        }
        handle = opened
        openedPath = path
        rejectedPath = null
        rejectedLastModified = -1L
        return opened
    }

    override fun close() {
        synchronized(lock) {
            if (handle != 0L) {
                NativeBridge.nativeSpeakerClose(handle)
                handle = 0L
                openedPath = null
            }
            rejectedPath = null
            rejectedLastModified = -1L
        }
    }

    companion object {
        const val SPEAKER_WEIGHT_BYTES = 7_243_904L

        private fun isValidWeightSize(file: File): Boolean =
            file.isFile && file.length() == SPEAKER_WEIGHT_BYTES
    }
}
