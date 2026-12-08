package com.waiwai.openramble.engine

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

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
    external fun nativeSetActiveThreads(handle: Long, threads: Int)
    external fun nativeTrim(handle: Long)
    external fun nativeRecognize(handle: Long, samples: FloatArray): String
    external fun nativeProcessText(rawText: String, configJson: String): String
    external fun nativeSegmenterCreate(sampleRate: Int): Long
    external fun nativeSegmenterObserve(handle: Long, peak: Float, count: Int): Int
    external fun nativeSegmenterReset(handle: Long)
    external fun nativeSegmenterClose(handle: Long)
    external fun nativeTailStart(totalSamples: Int, segmentCounts: IntArray, minTailSamples: Int): IntArray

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
        val out = nativeProcessText(rawText, json.encodeToString(config))
        return json.decodeFromString(out)
    }

    fun decodeRecognizeResult(rawJson: String): RecognizeResult =
        json.decodeFromString(rawJson)

    fun tailStart(totalSamples: Int, segmentCounts: IntArray, minTailSamples: Int): Pair<Int, Int> {
        ensureLoaded()
        val pair = nativeTailStart(totalSamples, segmentCounts, minTailSamples)
        return if (pair.size >= 2) pair[0] to pair[1] else segmentCounts.size to totalSamples
    }
}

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

    /** Returns cut offset within the pending segment, or null if no cut yet. */
    fun observe(peak: Float, count: Int): Int? {
        val h = handle
        if (h == 0L) return null
        val cut = NativeBridge.nativeSegmenterObserve(h, peak, count)
        return if (cut >= 0) cut else null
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

/**
 * Thread-safe owner of one loaded OpenRamble C recognition engine handle.
 *
 * A single model stays memory-mapped and shared by the main app and the voice
 * keyboard IME; only one recognition runs at a time, and `abort()` can safely
 * interrupt an in-flight run from any thread.
 */
class SpeechEngine {
    private val mutex = Mutex()

    @Volatile
    private var handle: Long = 0L

    @Volatile
    private var openedPath: String? = null

    @Volatile
    var lastKernels: String = ""
        private set

    val isReady: Boolean
        get() = handle != 0L

    suspend fun open(modelFile: File, threads: Int = 0) = withContext(Dispatchers.Default) {
        mutex.withLock {
            val path = modelFile.absolutePath
            if (handle != 0L && openedPath == path) return@withLock
            if (handle != 0L) {
                NativeBridge.nativeClose(handle)
                handle = 0L
                openedPath = null
            }
            NativeBridge.ensureLoaded()
            lastKernels = NativeBridge.nativeProcessorKernels()
            val newHandle = NativeBridge.nativeOpen(path, threads)
            if (newHandle == 0L) {
                error("Could not open voice model.")
            }
            handle = newHandle
            openedPath = path
        }
    }

    suspend fun setVocabulary(terms: List<String>) = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h != 0L) {
                NativeBridge.nativeSetVocabulary(h, terms.toTypedArray())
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

    fun abortCurrent() {
        val h = handle
        if (h != 0L) {
            NativeBridge.nativeAbort(h)
        }
    }

    suspend fun recognize(samples: FloatArray): RecognizeResult = withContext(Dispatchers.Default) {
        mutex.withLock {
            val h = handle
            if (h == 0L) {
                return@withLock RecognizeResult(status = "error", error = "The voice model is not open.")
            }
            NativeBridge.nativeClearAbort(h)
            val raw = NativeBridge.nativeRecognize(h, samples)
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
                NativeBridge.nativeClose(current)
            }
        }
    }
}
