package com.waiwai.openramble.model

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import com.waiwai.openramble.R
import com.waiwai.openramble.engine.NativeBridge
import com.waiwai.openramble.engine.NativeSpeakerEmbedder
import com.waiwai.openramble.engine.NativeSpeechSegmenter
import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.PipelineConfigInput
import com.waiwai.openramble.engine.PipelineReplacementInput
import com.waiwai.openramble.engine.PipelineSnippetInput
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.system.AudioDecoder
import com.waiwai.openramble.system.AudioImportException
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.Clipboard
import com.waiwai.openramble.system.PcmBlocks
import com.waiwai.openramble.system.RecordingService
import com.waiwai.openramble.system.WavFile
import com.waiwai.openramble.system.WhisperGain
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID
import kotlin.math.abs

sealed interface Notice {
    data object Copied : Notice
    data object MicrophoneDenied : Notice
    data object DiscardUndo : Notice
    data class Message(val text: String) : Notice
    data class Error(val text: String) : Notice
}

enum class VoiceLockTeachingFeedback {
    TOO_QUIET,
    TOO_NOISY,
    ANOTHER_VOICE,
    SILENCE,
    MICROPHONE_MISSING,
}

enum class VoiceLockTeachingPhase {
    IDLE,
    LISTENING,
    MICROPHONE_DENIED,
    COMPLETED,
}

data class VoiceLockTeachingUiState(
    val phase: VoiceLockTeachingPhase = VoiceLockTeachingPhase.IDLE,
    val enrolledSeconds: Double = 0.0,
    val requiredSeconds: Double = VoiceLockGate.DEFAULT_REQUIRED_ENROLLED_SECONDS,
    val level: Float = 0f,
    val promptIndex: Int = 0,
    val feedback: VoiceLockTeachingFeedback? = null,
    val microphoneName: String? = null,
)

data class DictationUiState(
    val isRecording: Boolean = false,
    val paused: Boolean = false,
    val isTranscribing: Boolean = false,
    val elapsedSec: Double = 0.0,
    val liveDraft: String = "",
    val skylineHeights: List<Int> = List(Skyline.COLUMNS) { 1 },
    val progressByTakeId: Map<String, Float> = emptyMap(),
    val draftsByTakeId: Map<String, String> = emptyMap(),
    val recentlyKeptTakeId: String? = null,
    val lastCopiedTakeId: String? = null,
    val stageResult: Take? = null,
    val lastDictationSummary: Pair<Long, String>? = null,
    val notice: Notice? = null,
    val kernels: String = "",
    val activeFlags: List<MomentFlag> = emptyList(),
    val continuingTakeId: String? = null,
    val pendingVoiceNoteTakeId: String? = null,
    /** The recording was begun with the voice keyboard. The keyboard ends no other. */
    val fromKeyboard: Boolean = false,
    /** Ghost takes nobody has closed yet, newest first. They are written nowhere else. */
    val ghostResults: List<Take> = emptyList(),
    val ghostWritingIds: Set<String> = emptySet(),
)

/**
 * Coordinates audio capture, live rolling preview, final offline transcription,
 * audio/video file import, and direct voice keyboard dictation.
 */
class DictationController(
    private val context: Context,
    private val scope: CoroutineScope,
    val store: TakeStore,
    val wordBook: WordBook,
    val settings: AppSettings,
    val engine: SpeechEngine,
    val voiceLock: VoiceLockController = VoiceLockController(
        store = VoiceLockProfileStore(File(context.filesDir, "voice-lock-profile.json")),
        embedder = NativeSpeakerEmbedder(File(context.filesDir, "models")),
    ),
    val statsStore: RambleStatsStore = RambleStatsStore(File(context.filesDir, "stats/ramble-stats.json")),
    val ghostMode: GhostModeController = GhostModeController(),
) {
    private val recorder = AudioRecorder()
    private val skyline = Skyline()
    private val levelHistory = FloatArray(Skyline.COLUMNS * Skyline.WINDOW) { 0f }

    private val _ui = MutableStateFlow(DictationUiState())
    val ui: StateFlow<DictationUiState> = _ui.asStateFlow()

    val voiceLockProfile: StateFlow<VoiceLockProfile?> = voiceLock.profile
    val voiceLockProfiles: StateFlow<Map<String, VoiceLockProfile>> = voiceLock.profiles
    val voiceLockModelReady: Boolean
        get() = voiceLock.isModelReady
    val activeInputDeviceUid: String?
        get() = recorder.activeInputDeviceUid
    val activeInputDeviceName: String?
        get() = recorder.activeInputDeviceName

    private val _teaching = MutableStateFlow(VoiceLockTeachingUiState())
    val teachingState: StateFlow<VoiceLockTeachingUiState> = _teaching.asStateFlow()
    private var teachingJob: Job? = null

    fun resetVoiceLockProfile() {
        stopVoiceLockTeaching()
        settings.setVoiceLockEnabled(false)
        voiceLock.reset()
    }

    fun markVoiceLockTeachingMicDenied() {
        stopVoiceLockTeaching()
        _teaching.value = VoiceLockTeachingUiState(phase = VoiceLockTeachingPhase.MICROPHONE_DENIED)
    }

    fun resetVoiceLockTeachingUI() {
        teachingJob?.cancel()
        teachingJob = null
        if (recorder.isRecording && !_ui.value.isRecording) {
            recorder.discard()
        }
        _teaching.value = VoiceLockTeachingUiState()
    }

    fun stopVoiceLockTeaching() {
        teachingJob?.cancel()
        teachingJob = null
        if (recorder.isRecording && !_ui.value.isRecording) {
            recorder.discard()
        }
        if (_teaching.value.phase != VoiceLockTeachingPhase.COMPLETED) {
            _teaching.value = _teaching.value.copy(phase = VoiceLockTeachingPhase.IDLE, level = 0f)
        }
    }

    /**
     * Actively teaches Voice Lock on the active microphone without requiring
     * the speech model. Captures 16 kHz mono frames, diagnoses quiet/noisy/other
     * voices, and turns Voice Lock on automatically once 12 s are learned.
     */
    fun startVoiceLockTeaching(fresh: Boolean = false) {
        if (_ui.value.isRecording) return
        teachingJob?.cancel()
        teachingJob = scope.launch {
            val tempFile = File(context.cacheDir, "openramble-teach-${UUID.randomUUID()}.wav")
            val pendingLock = Any()
            val pending = ArrayList<Float>(WavFile.SAMPLE_RATE * 4)

            try {
                recorder.start(tempFile) { frame ->
                    synchronized(pendingLock) {
                        for (s in frame) pending.add(s)
                    }
                }
            } catch (_: Throwable) {
                tempFile.delete()
                _teaching.value = VoiceLockTeachingUiState(
                    phase = VoiceLockTeachingPhase.LISTENING,
                    feedback = VoiceLockTeachingFeedback.MICROPHONE_MISSING,
                )
                return@launch
            }

            try {
                val deviceUid = recorder.activeInputDeviceUid
                if (fresh) {
                    voiceLock.reset(deviceUid)
                }
                val required = VoiceLockGate.DEFAULT_REQUIRED_ENROLLED_SECONDS
                var enrolled = voiceLock.profileForDevice(deviceUid)?.enrolledSeconds ?: 0.0
                var promptIndex = 0
                var feedback: VoiceLockTeachingFeedback? = null
                var lastVoicedMs = System.currentTimeMillis()
                val chunkSamples = (3.5 * WavFile.SAMPLE_RATE).toInt()

                _teaching.value = VoiceLockTeachingUiState(
                    phase = VoiceLockTeachingPhase.LISTENING,
                    enrolledSeconds = enrolled.coerceAtMost(required),
                    requiredSeconds = required,
                    level = 0f,
                    promptIndex = promptIndex,
                    feedback = null,
                    microphoneName = recorder.activeInputDeviceName,
                )

                while (isActive) {
                    delay(60L)
                    val level = recorder.level()
                    val nowMs = System.currentTimeMillis()
                    if (level > 0.08f) {
                        lastVoicedMs = nowMs
                        if (feedback == VoiceLockTeachingFeedback.SILENCE) feedback = null
                    } else if (nowMs - lastVoicedMs >= 6_000L) {
                        feedback = VoiceLockTeachingFeedback.SILENCE
                        synchronized(pendingLock) { pending.clear() }
                    }

                    _teaching.value = VoiceLockTeachingUiState(
                        phase = VoiceLockTeachingPhase.LISTENING,
                        enrolledSeconds = enrolled.coerceAtMost(required),
                        requiredSeconds = required,
                        level = level,
                        promptIndex = promptIndex,
                        feedback = feedback,
                        microphoneName = recorder.activeInputDeviceName,
                    )

                    val chunk: FloatArray? = synchronized(pendingLock) {
                        if (pending.size >= chunkSamples) {
                            val arr = FloatArray(pending.size) { pending[it] }
                            pending.clear()
                            arr
                        } else {
                            null
                        }
                    }
                    if (chunk == null || !voiceLock.isModelReady) continue

                    val activeUid = recorder.activeInputDeviceUid ?: deviceUid
                    val result = withContext(Dispatchers.Default) {
                        voiceLock.enrollTeachingChunk(chunk, activeUid, fresh = false)
                    }
                    when (result) {
                        is VoiceLockEnrollResult.Accepted -> {
                            enrolled = result.profile.enrolledSeconds
                            feedback = null
                            promptIndex = (promptIndex + 1) % 4
                            if (result.profile.isReady(required)) {
                                settings.setVoiceLockEnabled(true)
                                _teaching.value = VoiceLockTeachingUiState(
                                    phase = VoiceLockTeachingPhase.COMPLETED,
                                    enrolledSeconds = required,
                                    requiredSeconds = required,
                                    level = 0f,
                                    promptIndex = promptIndex,
                                    feedback = null,
                                    microphoneName = recorder.activeInputDeviceName,
                                )
                                return@launch
                            }
                        }
                        is VoiceLockEnrollResult.Rejected -> {
                            when (result.reason) {
                                VoiceLockEnrollmentRejection.TOO_SHORT -> Unit
                                VoiceLockEnrollmentRejection.TOO_QUIET ->
                                    feedback = VoiceLockTeachingFeedback.TOO_QUIET
                                VoiceLockEnrollmentRejection.TOO_NOISY ->
                                    feedback = VoiceLockTeachingFeedback.TOO_NOISY
                                VoiceLockEnrollmentRejection.ANOTHER_VOICE ->
                                    feedback = VoiceLockTeachingFeedback.ANOTHER_VOICE
                            }
                        }
                    }
                }
            } finally {
                if (recorder.isRecording) {
                    recorder.discard()
                }
                tempFile.delete()
            }
        }
    }

    fun clearStageResult() {
        if (_ui.value.stageResult != null) {
            _ui.value = _ui.value.copy(stageResult = null)
        }
    }

    fun dismissGhostResult(id: String) {
        _ui.value = _ui.value.copy(ghostResults = _ui.value.ghostResults.filterNot { it.id == id })
    }

    fun applyRetention(nowMs: Long = System.currentTimeMillis()) {
        val keep = settings.state.value.keepDictations
        if (keep == KeepDictations.NEVER) {
            val completed = store.takes.value.filter { it.state != TakeState.WRITING && it.id != activeTakeId }
            for (take in completed) {
                store.delete(take.id)
            }
            return
        }
        val maxAge = keep.maxAgeMs
        if (maxAge != null) {
            store.pruneOlderThan(maxAge, nowMs)
        }
    }

    fun deleteTake(id: String) {
        store.delete(id)
        if (_ui.value.stageResult?.id == id) {
            _ui.value = _ui.value.copy(stageResult = null)
        }
    }

    fun clearAllTakes() {
        store.clearAll()
        _ui.value = _ui.value.copy(stageResult = null, ghostResults = emptyList(), lastDictationSummary = null)
    }

    /** With "Never", words written again on a take's own page go when the page is closed, not before. */
    fun closeTakePage(id: String) {
        if (settings.state.value.keepDictations != KeepDictations.NEVER || _ui.value.continuingTakeId == id) return
        if (store.take(id)?.state == TakeState.WRITTEN) store.delete(id)
    }

    init {
        store.recoverUnlisted(
            keep = settings.state.value.keepDictations != KeepDictations.NEVER && !ghostMode.isActive.value,
        )
        applyRetention()
    }

    private var activeTakeId: String? = null
    private var activeAudioFile: File? = null
    private var recordingForIme: Boolean = false
    private var meteringJob: Job? = null
    private var livePreviewJob: Job? = null
    private var liveStream: LiveSegmentStream? = null
    private var noticeJob: Job? = null
    private var keptBadgeJob: Job? = null
    private var discardJob: Job? = null
    private var pendingDiscard: PendingDiscard? = null

    private data class PendingDiscard(
        val id: String,
        val file: File,
        val durationSec: Double,
        val deviceUid: String?,
        val liveDraft: String,
    )

    internal data class StreamedResult(
        val texts: List<String>,
        val words: List<List<NativeTimedWord>>,
        val sampleCounts: List<Int>,
        val conditioned: List<Boolean>,
        val failed: Boolean,
    ) {
        suspend fun appendTo(
            totalSamples: Int,
            kept: Int,
            tailStart: Int,
            allText: StringBuilder,
            allWords: MutableList<NativeTimedWord>,
            recognizeTail: suspend () -> Boolean,
        ): Boolean {
            fun appendSegment(index: Int, start: Long) {
                val text = texts[index].trim()
                if (text.isNotEmpty()) {
                    if (allText.isNotEmpty()) allText.append(' ')
                    allText.append(text)
                }
                val offset = start * 1000L / WavFile.SAMPLE_RATE
                for (word in words[index]) {
                    allWords.add(word.copy(t0Ms = word.t0Ms + offset, t1Ms = word.t1Ms + offset))
                }
            }

            var offset = 0L
            for (i in 0 until kept) {
                appendSegment(i, offset)
                offset += sampleCounts[i]
            }
            val beforeTail = allText.length
            val wordCount = allWords.size
            val hasTail = tailStart < totalSamples
            val tailConditioned = !hasTail || recognizeTail()
            // Only a folded-back piece can be overwritten by a blank retry.
            // A filtered blank may intentionally exclude a different voice.
            if (hasTail && kept == texts.lastIndex && allText.length == beforeTail &&
                !tailConditioned && conditioned.getOrNull(kept) == false && texts[kept].isNotBlank()
            ) {
                allWords.subList(wordCount, allWords.size).clear()
                appendSegment(kept, offset)
            }
            val keptConditioned = kept == 0 ||
                (conditioned.size == sampleCounts.size && (0 until kept).all { conditioned[it] })
            return (kept > 0 || hasTail) && keptConditioned && tailConditioned
        }
    }

    /**
     * Recognizes pause-bounded segments during recording via `ramble-core`'s
     * `SpeechSegmenter` over JNI. Keeps at most one decode in flight; any error
     * abandons the stream so `stopAndTranscribe` falls back to whole-take decode.
     */
    private inner class LiveSegmentStream {
        private val segmenter = NativeSpeechSegmenter(WavFile.SAMPLE_RATE)
        private val pendingLock = Any()
        private var pending = FloatArray(WavFile.SAMPLE_RATE * 20)
        private var pendingLen = 0
        private val channel = Channel<FloatArray>(Channel.UNLIMITED)

        @Volatile
        var hasSubmittedSegment: Boolean = false
            private set

        @Volatile
        private var cancelled: Boolean = false

        @Volatile
        private var failed: Boolean = false

        private val texts = mutableListOf<String>()
        private val words = mutableListOf<List<NativeTimedWord>>()
        private val sampleCounts = mutableListOf<Int>()
        private val conditioned = mutableListOf<Boolean>()

        private val worker: Job = scope.launch(Dispatchers.Default) {
            for (segment in channel) {
                if (cancelled || failed) continue
                val boostedSegment = WhisperGain.apply(segment, enabled = settings.state.value.whisperMode)
                val cond = if (settings.state.value.voiceLockEnabled && engine.hasSpeakerCond) {
                    voiceLock.prepareSpeakerConditioning(
                        enabled = true,
                        samples16k = boostedSegment,
                        activeDeviceUID = recorder.activeInputDeviceUid,
                    )
                } else {
                    null
                }
                val res = runCatching {
                    engine.recognize(boostedSegment, cond?.first, cond?.second)
                }.getOrNull()
                if (res == null || res.status != "ok") {
                    failed = true
                    continue
                }
                texts.add(res.text.trim())
                words.add(res.words)
                sampleCounts.add(segment.size)
                conditioned.add(res.usedSpeakerConditioning)
                val joined = texts.filter { it.isNotEmpty() }.joinToString(" ")
                if (joined.isNotEmpty() && recorder.isRecording && !cancelled && !requiresMatch) {
                    _ui.value = _ui.value.copy(liveDraft = joined)
                }
            }
        }

        fun onFrame(frame: FloatArray) {
            if (cancelled || failed || frame.isEmpty()) return
            var peak = 0f
            for (s in frame) {
                val a = abs(s)
                if (a > peak) peak = a
            }
            var readySegment: FloatArray? = null
            synchronized(pendingLock) {
                val needed = pendingLen + frame.size
                if (needed > pending.size) {
                    val grown = FloatArray(maxOf(needed, pending.size * 2))
                    System.arraycopy(pending, 0, grown, 0, pendingLen)
                    pending = grown
                }
                System.arraycopy(frame, 0, pending, pendingLen, frame.size)
                pendingLen = needed

                val cut = segmenter.observe(peak, frame.size)
                if (cut != null && cut > 0 && cut <= pendingLen) {
                    readySegment = pending.copyOfRange(0, cut)
                    val rem = pendingLen - cut
                    if (rem > 0) {
                        System.arraycopy(pending, cut, pending, 0, rem)
                    }
                    pendingLen = rem
                }
            }
            readySegment?.let { seg ->
                if (!hasSubmittedSegment) {
                    hasSubmittedSegment = true
                    // Stop rolling preview once real pause-bounded streaming takes over.
                    livePreviewJob?.cancel()
                    livePreviewJob = null
                }
                channel.trySend(seg)
            }
        }

        suspend fun finishAndDrain(): StreamedResult {
            channel.close()
            worker.join()
            synchronized(pendingLock) { segmenter.close() }
            return StreamedResult(
                texts = texts.toList(),
                words = words.toList(),
                sampleCounts = sampleCounts.toList(),
                conditioned = conditioned.toList(),
                failed = failed || cancelled,
            )
        }

        fun cancel() {
            cancelled = true
            channel.close()
            worker.cancel()
            synchronized(pendingLock) { segmenter.close() }
        }
    }

    /** Recognition ended without words; [failure] says whether it was cut short or went wrong. */
    private class RecognitionStopped(val failure: TakeFailure) : Exception()

    /** The app's own words, in the language the person chose. */
    private fun text(@StringRes id: Int): String = AppLanguage.localized(context).getString(id)

    suspend fun onModelReady(file: File?) {
        if (file == null) {
            engine.close()
            _ui.value = _ui.value.copy(kernels = "")
            return
        }
        runCatching {
            engine.open(file, threads = 0)
            syncVocabulary()
            _ui.value = _ui.value.copy(kernels = engine.lastKernels.ifEmpty { NativeBridge.processorKernels() })
        }.onFailure {
            showNotice(Notice.Error(text(R.string.notice_model_not_opened)), 4000L)
        }.getOrThrow()
    }

    fun syncVocabulary() {
        scope.launch {
            if (engine.isReady) {
                engine.setVocabulary(wordBook.acousticVocabulary())
            }
        }
    }

    private var pausedAudio: Pair<File?, Double>? = null
    private var activeGhostRecording: Boolean = false
    private var pauseTracker: PauseTracker? = null
    private var continuationTargetId: String? = null
    private var previousRoute: String? = null
    private var mixedRoutes = false
    private val requiresMatch: Boolean
        get() = settings.state.value.voiceLockEnabled && voiceLock.hasEnrolledVoice

    fun dropMomentFlag(label: String? = null): MomentFlag? {
        if (!_ui.value.isRecording) return null
        val offsetMs = (recorder.durationSeconds * 1000.0).toLong().coerceAtLeast(0L)
        val flag = MomentFlag(
            id = UUID.randomUUID().toString(),
            offsetMs = offsetMs,
            label = label,
            createdAtMs = System.currentTimeMillis(),
        )
        _ui.value = _ui.value.copy(activeFlags = _ui.value.activeFlags + flag)
        return flag
    }

    fun startContinuation(takeId: String): Boolean {
        // Ghost Mode writes no dictation to disk; never disable it or
        // persist a rolling continuation onto a disk Take while active.
        if (ghostMode.isActive.value) return false
        if (store.take(takeId) == null) return false
        continuationTargetId = takeId
        val started = startRecording(forIme = false)
        if (!started) {
            continuationTargetId = null
        } else {
            _ui.value = _ui.value.copy(continuingTakeId = takeId)
        }
        return started
    }

    fun fixTakeWord(takeId: String, wordIndex: Int, correctedWritten: String, always: Boolean): Take? {
        val current = store.take(takeId) ?: return null
        val updated = TapWordFixer.applyFix(current, wordIndex, correctedWritten, wordBook, always)
        store.update(takeId) { updated }
        return updated
    }

    fun dismissVoiceNoteSheet(keepInHistory: Boolean = true) {
        val id = _ui.value.pendingVoiceNoteTakeId ?: return
        _ui.value = _ui.value.copy(pendingVoiceNoteTakeId = null)
        if (!keepInHistory || store.isTemporary(id)) {
            store.delete(id)
        }
    }

    // A hold ends the actual AudioRecord session. Keep the completed WAV (or RAM
    // buffer in Ghost Mode) and append new PCM on resume across infinite pauses.
    fun pauseRecording() {
        if (!_ui.value.isRecording || _ui.value.paused || recordingForIme) return
        stopMeteringAndPreview()
        liveStream?.cancel()
        liveStream = null
        previousRoute = recorder.activeInputDeviceUid
        pauseTracker?.pause(System.currentTimeMillis())
        if (activeGhostRecording) {
            recorder.pauseInMemory()
        } else {
            val (file, duration) = recorder.stop()
            pausedAudio = file to duration
            val id = activeTakeId
            if (id != null && file != null) {
                store.hold(
                    Take(
                        id = id,
                        durationSec = duration,
                        audioFileName = file.name,
                        flags = _ui.value.activeFlags,
                        state = TakeState.WRITING,
                    ),
                )
            }
        }
        RecordingService.stop(context)
        _ui.value = _ui.value.copy(
            paused = true,
            elapsedSec = recorder.durationSeconds,
            skylineHeights = List(Skyline.COLUMNS) { 1 },
        )
    }

    fun resumeRecording() {
        if (!_ui.value.paused) return
        if (activeGhostRecording) {
            try {
                recorder.startInMemory(append = true)
            } catch (_: Exception) {
                showNotice(Notice.Error(text(R.string.notice_microphone_failed)), 3200L)
                return
            }
        } else {
            val file = pausedAudio?.first ?: return
            try {
                recorder.start(file, append = true)
            } catch (_: Exception) {
                showNotice(Notice.Error(text(R.string.notice_microphone_failed)), 3200L)
                return
            }
            pausedAudio = null
        }
        pauseTracker?.resume(System.currentTimeMillis())
        RecordingService.start(context)
        _ui.value = _ui.value.copy(paused = false)
        startMetering()
        startLivePreview()
    }

    private fun closeAudio(): Pair<File?, Double> {
        val result = pausedAudio ?: recorder.stop()
        pausedAudio = null
        previousRoute = null
        return result
    }

    private fun closeGhostAudio(): Pair<PcmBlocks, Double> {
        val result = recorder.stopInMemory()
        previousRoute = null
        return result
    }

    fun startRecording(forIme: Boolean = false): Boolean {
        if (_ui.value.isRecording) return true
        if (!engine.isReady) {
            showNotice(Notice.Message(text(R.string.notice_model_getting_ready)), 2400L)
            return false
        }
        finalizePendingDiscard()
        if (settings.state.value.keepDictations == KeepDictations.NEVER) {
            // Words written again from the list have been read by now.
            store.takes.value
                .filter { it.state == TakeState.WRITTEN && it.id != continuationTargetId }
                .forEach { store.delete(it.id) }
        }

        val id = UUID.randomUUID().toString()
        val isGhost = ghostMode.isActive.value
        if (isGhost) {
            continuationTargetId = null
        }
        val stream = runCatching { LiveSegmentStream() }.getOrNull()
        var wavFile: File? = null
        try {
            if (isGhost) {
                recorder.startInMemory(
                    append = false,
                    onFrame = stream?.let { s -> { frame -> s.onFrame(frame) } },
                )
            } else {
                val dest = store.newAudioFile(id)
                wavFile = dest
                recorder.start(
                    destination = dest,
                    append = false,
                    onFrame = stream?.let { s -> { frame -> s.onFrame(frame) } },
                )
            }
        } catch (t: Throwable) {
            stream?.cancel()
            wavFile?.delete()
            showNotice(Notice.Error(text(R.string.notice_microphone_failed)), 3200L)
            return false
        }

        mixedRoutes = false
        activeGhostRecording = isGhost
        pauseTracker = PauseTracker(id).apply { start(System.currentTimeMillis()) }
        liveStream = stream
        activeTakeId = id
        activeAudioFile = wavFile
        recordingForIme = forIme
        skyline.reset()
        levelHistory.fill(0f)

        if (!forIme) {
            RecordingService.start(context)
        }

        _ui.value = _ui.value.copy(
            isRecording = true,
            paused = false,
            elapsedSec = 0.0,
            liveDraft = "",
            skylineHeights = List(Skyline.COLUMNS) { 1 },
            stageResult = null,
            notice = null,
            activeFlags = emptyList(),
            fromKeyboard = forIme,
            // The keyboard is used inside other apps, where nobody has seen these yet.
            ghostResults = if (forIme) _ui.value.ghostResults else emptyList(),
        )

        startMetering()
        startLivePreview()
        return true
    }

    /** [onImeResult] is given the words, and answers whether it put them where the person is writing. */
    fun stopAndTranscribe(
        toneStyle: ToneStyle = settings.state.value.toneStyle,
        targetPackage: String? = null,
        onImeResult: ((String) -> Boolean)? = null,
    ) {
        if (!_ui.value.isRecording) return
        stopMeteringAndPreview()
        val stream = liveStream
        liveStream = null
        // Only abort a throwaway rolling preview; let a committed pause-bounded
        // segment finish so its work is reused instead of redone at key-up.
        if (stream == null || !stream.hasSubmittedSegment) {
            engine.abortCurrent()
        }

        val id = activeTakeId ?: UUID.randomUUID().toString()
        val wasIme = recordingForIme
        val wasGhost = activeGhostRecording
        val targetContinueId = continuationTargetId
        val capturedFlags = _ui.value.activeFlags
        val lastDraft = _ui.value.liveDraft
        val deviceUid = if (mixedRoutes || (previousRoute != null && previousRoute != recorder.activeInputDeviceUid)) null
            else recorder.activeInputDeviceUid

        pauseTracker?.finish(System.currentTimeMillis())
        pauseTracker = null
        activeTakeId = null
        activeAudioFile = null
        activeGhostRecording = false
        continuationTargetId = null
        recordingForIme = false

        if (!wasIme) {
            RecordingService.stop(context)
        }

        _ui.value = _ui.value.copy(
            isRecording = false,
            paused = false,
            elapsedSec = 0.0,
            liveDraft = "",
            skylineHeights = List(Skyline.COLUMNS) { 1 },
            activeFlags = emptyList(),
            continuingTakeId = null,
            fromKeyboard = false,
        )

        // Ghost Mode: the sound and the words stay in memory and are never written to a file.
        if (wasGhost) {
            val (sound, duration) = closeGhostAudio()
            val memoryFull = recorder.ranOutOfMemory
            if (sound.size == 0 || duration < 0.25) {
                stream?.cancel()
                sound.wipe()
                if (wasIme) onImeResult?.invoke("") else showNotice(Notice.Message(text(R.string.notice_too_short)), 1800L)
                return
            }
            if (memoryFull) showNotice(Notice.Message(text(R.string.notice_ghost_memory_full)), durationMs = null)
            _ui.value = _ui.value.copy(ghostWritingIds = _ui.value.ghostWritingIds + id)
            scope.launch {
                val streamed = stream?.finishAndDrain()
                transcribeGhostInMemory(
                    id = id,
                    sound = sound,
                    duration = duration,
                    flags = capturedFlags,
                    autoCopy = !wasIme && settings.state.value.autoCopy,
                    streamed = streamed,
                    deviceUid = deviceUid,
                    toneStyle = toneStyle,
                    targetPackage = targetPackage,
                    memoryFull = memoryFull,
                    insert = onImeResult.takeIf { wasIme },
                )
            }
            return
        }

        val (wavFile, duration) = closeAudio()
        if (wavFile == null || !wavFile.exists() || duration < 0.25) {
            stream?.cancel()
            store.release()
            wavFile?.delete()
            if (wasIme) {
                onImeResult?.invoke("")
            } else {
                showNotice(Notice.Message(text(R.string.notice_too_short)), 1800L)
            }
            return
        }

        val take = Take(
            id = id,
            createdAtMs = System.currentTimeMillis(),
            durationSec = duration,
            audioFileName = wavFile.name,
            flags = capturedFlags,
            state = TakeState.WRITING,
        )
        store.add(take)
        store.release()
        if (lastDraft.isNotBlank()) {
            setDraft(id, lastDraft)
        }

        scope.launch {
            val streamed = stream?.finishAndDrain()
            val written = transcribeTake(
                id,
                autoCopy = !wasIme && settings.state.value.autoCopy,
                streamed = streamed,
                fromMicrophone = true,
                deviceUid = deviceUid,
                continuationTargetTakeId = targetContinueId,
                toneStyle = toneStyle,
                targetPackage = targetPackage,
            )
            if (wasIme) {
                onImeResult?.invoke(written.orEmpty())
            }
        }
    }

    fun stopFromExternal() {
        stopAndTranscribe(onImeResult = null)
    }

    fun discardRecording() {
        if (!_ui.value.isRecording) return
        stopMeteringAndPreview()
        liveStream?.cancel()
        liveStream = null
        engine.abortCurrent()
        val id = activeTakeId ?: UUID.randomUUID().toString()
        val wasIme = recordingForIme
        val wasGhost = activeGhostRecording
        val lastDraft = _ui.value.liveDraft
        val deviceUid = if (mixedRoutes || (previousRoute != null && previousRoute != recorder.activeInputDeviceUid)) null
            else recorder.activeInputDeviceUid
        pauseTracker?.abort(DraftRecoveryReason.USER_CANCELLED, System.currentTimeMillis())
        pauseTracker = null
        activeTakeId = null
        activeAudioFile = null
        activeGhostRecording = false
        continuationTargetId = null
        recordingForIme = false
        if (!wasIme) {
            RecordingService.stop(context)
        }
        _ui.value = _ui.value.copy(
            isRecording = false,
            paused = false,
            elapsedSec = 0.0,
            liveDraft = "",
            skylineHeights = List(Skyline.COLUMNS) { 1 },
            activeFlags = emptyList(),
            continuingTakeId = null,
            fromKeyboard = false,
        )
        if (wasGhost) {
            closeGhostAudio().first.wipe()
            ghostMode.buffer.wipe()
            return
        }
        val (wavFile, duration) = closeAudio()
        finalizePendingDiscard()
        if (!wasIme && wavFile != null && wavFile.exists() && duration >= 0.25) {
            pendingDiscard = PendingDiscard(
                id = id,
                // Android may end the app before the five seconds are over.
                file = store.setAside(wavFile),
                durationSec = duration,
                deviceUid = deviceUid,
                liveDraft = lastDraft,
            )
            showNotice(Notice.DiscardUndo, 5_000L)
            discardJob = scope.launch {
                delay(5_000L)
                finalizePendingDiscard()
            }
        } else {
            wavFile?.delete()
        }
        store.release()
    }

    fun undoDiscard() {
        val held = pendingDiscard ?: return
        pendingDiscard = null
        discardJob?.cancel()
        discardJob = null
        clearNotice()
        if (!held.file.exists()) return
        val file = store.takeBack(held.file)

        val take = Take(
            id = held.id,
            createdAtMs = System.currentTimeMillis(),
            durationSec = held.durationSec,
            audioFileName = file.name,
            state = TakeState.WRITING,
        )
        store.add(take)
        if (held.liveDraft.isNotBlank()) {
            setDraft(held.id, held.liveDraft)
        }
        scope.launch {
            transcribeTake(
                held.id,
                autoCopy = settings.state.value.autoCopy,
                streamed = null,
                fromMicrophone = true,
                deviceUid = held.deviceUid,
            )
        }
    }

    private fun finalizePendingDiscard() {
        discardJob?.cancel()
        discardJob = null
        pendingDiscard?.file?.delete()
        pendingDiscard = null
    }

    /** Adds what a `.ramblepack` holds. It is read off the main thread, for it can carry hours of sound. */
    fun importPack(uri: Uri) {
        scope.launch {
            val message = runCatching {
                val pack = withContext(Dispatchers.IO) {
                    ContinuityPackStore.read {
                        context.contentResolver.openInputStream(uri) ?: error("The pack did not open")
                    }
                }
                val merged = ContinuityPackStore.mergeInto(pack, store, wordBook, settings.state.value)
                AppLanguage.localized(context)
                    .getString(R.string.notice_pack_imported, merged.addedTakes, merged.addedWords)
            }.getOrElse { text(R.string.notice_pack_not_imported) }
            showMessage(message)
        }
    }

    fun importAudioUri(uri: Uri) {
        importExternalAudioUri(uri, asVoiceNoteSheet = false)
    }

    /**
     * Imports a shared voice message (`ACTION_SEND` from messaging apps) and
     * immediately opens the inline Voice-Note Reader sheet with 1-tap Copy & Save.
     */
    fun importVoiceNoteUri(uri: Uri) {
        importExternalAudioUri(uri, asVoiceNoteSheet = true)
    }

    private fun importExternalAudioUri(uri: Uri, asVoiceNoteSheet: Boolean) {
        if (!engine.isReady) {
            showNotice(Notice.Message(text(R.string.notice_model_needed_for_files)), 2800L)
            return
        }
        val id = UUID.randomUUID().toString()
        val ghost = ghostMode.isActive.value
        // What may not be kept is shown in its sheet, and goes when the sheet is closed.
        val temporary = ghost || settings.state.value.keepDictations == KeepDictations.NEVER
        val wavFile = if (temporary) store.newTemporaryAudioFile(id) else store.newAudioFile(id)
        val placeholder = Take(
            id = id,
            createdAtMs = System.currentTimeMillis(),
            durationSec = 0.0,
            audioFileName = wavFile.name,
            state = TakeState.WRITING,
            sourceKind = if (asVoiceNoteSheet) "voice_note" else "import",
        )
        if (temporary) store.addTemporary(placeholder) else store.add(placeholder)
        if (asVoiceNoteSheet || temporary) {
            dismissVoiceNoteSheet()
            _ui.value = _ui.value.copy(pendingVoiceNoteTakeId = id)
        }

        scope.launch {
            try {
                val duration = AudioDecoder.decodeToWav16k(context, uri, wavFile)
                if (store.take(id) == null) {
                    // Closed or deleted while the file was still being read.
                    wavFile.delete()
                    return@launch
                }
                store.update(id) { it.copy(durationSec = duration) }
                transcribeTake(id, autoCopy = false, ghost = ghost)
            } catch (t: Throwable) {
                wavFile.delete()
                if (store.take(id) == null) return@launch
                val failure = AudioImportException.failureOf(t)
                store.update(id) {
                    it.copy(
                        audioFileName = null,
                        state = TakeState.FAILED,
                        failure = failure,
                    )
                }
                showNotice(Notice.Error(text(Wording.failure(failure))), 3200L)
            }
        }
    }

    fun rewriteTake(id: String) {
        scope.launch {
            store.update(id) { it.copy(state = TakeState.WRITING, failure = null) }
            transcribeTake(id, autoCopy = false)
        }
    }

    fun copyTake(take: Take) {
        if (!take.hasWords) return
        Clipboard.copy(context, take.text)
        _ui.value = _ui.value.copy(lastCopiedTakeId = take.id)
        showNotice(Notice.Copied, 1600L)
    }

    fun copyText(text: String) {
        if (text.isBlank()) return
        Clipboard.copy(context, text)
        showNotice(Notice.Copied, 1600L)
    }

    fun showMicrophoneDenied() {
        showNotice(Notice.MicrophoneDenied, durationMs = null)
    }

    fun clearNotice() {
        noticeJob?.cancel()
        _ui.value = _ui.value.copy(notice = null)
    }

    fun showMessage(text: String) {
        showNotice(Notice.Message(text), 2600L)
    }

    fun onTrimMemory() {
        scope.launch {
            if (!_ui.value.isRecording && !_ui.value.isTranscribing) {
                engine.trim()
            }
        }
    }

    private suspend fun recognizeRange(
        id: String,
        samples: FloatArray,
        rangeStart: Int,
        allText: StringBuilder,
        allWords: MutableList<NativeTimedWord>,
        speakerCond: Pair<FloatArray, FloatArray>? = null,
    ): Boolean {
        // The rule every platform cuts by (core/ramble-audio `pauses`).
        val ends = NativeBridge.pieceEnds(samples, rangeStart)
        var offset = rangeStart
        var allConditioned = true
        var anyChunk = false
        for (end in ends) {
            if (end <= offset) continue
            val slice = samples.copyOfRange(offset, end)
            val chunkFddt = speakerCond?.second?.let { fullFddt ->
                val totalSteps = fullFddt.size / 4
                if (totalSteps <= 0) {
                    FloatArray(0)
                } else {
                    val step = 1280
                    val t0 = (offset / step).coerceIn(0, totalSteps - 1)
                    val t1 = ((end + step - 1) / step).coerceIn(t0 + 1, totalSteps)
                    fullFddt.copyOfRange(t0 * 4, t1 * 4)
                }
            }
            val res = engine.recognize(slice, speakerCond?.first, chunkFddt)
            if (res.status != "ok") {
                throw RecognitionStopped(failureOf(res.status))
            }
            anyChunk = true
            allConditioned = allConditioned && res.usedSpeakerConditioning
            val offsetMs = (offset.toLong() * 1000L) / WavFile.SAMPLE_RATE.toLong()
            val chunkText = res.text.trim()
            if (chunkText.isNotEmpty()) {
                if (allText.isNotEmpty()) allText.append(' ')
                allText.append(chunkText)
            }
            for (w in res.words) {
                allWords.add(
                    NativeTimedWord(
                        text = w.text,
                        t0Ms = w.t0Ms + offsetMs,
                        t1Ms = w.t1Ms + offsetMs,
                    ),
                )
            }
            offset = end
            if (ends.size > 1) {
                setProgress(id, offset.toFloat() / samples.size.toFloat())
                if (allText.isNotEmpty()) {
                    setDraft(id, allText.toString())
                }
            }
        }
        return anyChunk && allConditioned
    }

    /** The voice to follow in [samples], when Voice Lock knows it and the model can follow it. */
    private suspend fun speakerConditioning(samples: FloatArray, deviceUid: String?): Pair<FloatArray, FloatArray>? {
        if (!settings.state.value.voiceLockEnabled || !engine.hasSpeakerCond) return null
        return withContext(Dispatchers.Default) {
            voiceLock.prepareSpeakerConditioning(
                enabled = true,
                samples16k = samples,
                activeDeviceUID = deviceUid,
            )
        }
    }

    /**
     * The words Voice Lock leaves of a recording. A take in History and a Ghost take go through the same
     * step; a Ghost take also teaches Voice Lock nothing, because that would be kept.
     */
    private suspend fun followVoice(
        raw: String,
        words: List<NativeTimedWord>,
        totalSamples: Int,
        partSamples: Int,
        conditioned: Boolean,
        deviceUid: String?,
        learn: Boolean,
        sound: (from: Int, to: Int) -> FloatArray,
    ): FollowedVoice {
        if (!settings.state.value.voiceLockEnabled || (conditioned && !requiresMatch)) return FollowedVoice(raw, words)
        val results = VoicePart.of(words, totalSamples, partSamples).map { part ->
            val startSec = part.from.toDouble() / WavFile.SAMPLE_RATE
            val timed = part.words.map { index ->
                val word = words[index]
                VoiceLockTimedWord(
                    startSeconds = (word.t0Ms.coerceAtLeast(0L) / 1000.0 - startSec).coerceAtLeast(0.0),
                    endSeconds = (word.t1Ms.coerceAtLeast(word.t0Ms).coerceAtLeast(0L) / 1000.0 - startSec)
                        .coerceAtLeast(0.0),
                )
            }
            part to withContext(Dispatchers.Default) {
                voiceLock.filterWordsAndMaybeEnroll(
                    enabled = true,
                    samples16k = sound(part.from, part.to),
                    words = timed,
                    activeDeviceUID = deviceUid,
                    learn = learn,
                )
            }
        }
        return FollowedVoice.of(raw, words, results, requiresMatch)
    }

    /**
     * Recognizes sound kept in memory from [start] to its end, a few minutes at a time, so that a long take
     * never has to stand in memory twice.
     */
    private suspend fun recognizeInMemory(
        id: String,
        sound: PcmBlocks,
        start: Int,
        allText: StringBuilder,
        allWords: MutableList<NativeTimedWord>,
        deviceUid: String?,
    ): Boolean {
        val total = sound.size
        var at = start
        var conditioned = true
        while (at < total) {
            val last = total - at <= GHOST_PART_SAMPLES
            val samples = withContext(Dispatchers.Default) {
                val part = sound.floats(at, if (last) total else at + GHOST_PART_SAMPLES * 2 / 3)
                val lifted = WhisperGain.apply(part, enabled = settings.state.value.whisperMode)
                // End where a pause is, as the cuts inside do, so that no word is cut in two.
                val cut = if (last) null else NativeBridge.pieceEnds(lifted, 0).dropLast(1).lastOrNull()
                if (cut != null && cut > 0) lifted.copyOf(cut) else lifted
            }
            val words = mutableListOf<NativeTimedWord>()
            conditioned = recognizeRange(id, samples, 0, allText, words, speakerConditioning(samples, deviceUid)) &&
                conditioned
            val offsetMs = at * 1000L / WavFile.SAMPLE_RATE
            words.mapTo(allWords) { it.copy(t0Ms = it.t0Ms + offsetMs, t1Ms = it.t1Ms + offsetMs) }
            at += samples.size
        }
        return conditioned && start < total
    }

    /**
     * Writes a Ghost take down. Its words go where the person is writing ([insert]) or wait on the Dictate
     * page until they are closed. Nothing of it reaches a file, and the sound is wiped at the end.
     */
    private suspend fun transcribeGhostInMemory(
        id: String,
        sound: PcmBlocks,
        duration: Double,
        flags: List<MomentFlag>,
        autoCopy: Boolean,
        streamed: StreamedResult?,
        deviceUid: String?,
        toneStyle: ToneStyle,
        targetPackage: String?,
        memoryFull: Boolean,
        insert: ((String) -> Boolean)?,
    ) {
        _ui.value = _ui.value.copy(isTranscribing = true)
        try {
            val allText = StringBuilder()
            val allWords = mutableListOf<NativeTimedWord>()
            val total = sound.size
            var usedStreamed = false
            var conditioned = false
            if (streamed != null && !streamed.failed && streamed.texts.isNotEmpty() &&
                streamed.texts.size == streamed.sampleCounts.size
            ) {
                val (kept, tailStart) = NativeBridge.tailStart(
                    total,
                    streamed.sampleCounts.toIntArray(),
                    3 * WavFile.SAMPLE_RATE,
                )
                if (tailStart <= total) {
                    usedStreamed = runCatching {
                        conditioned = streamed.appendTo(total, kept, tailStart, allText, allWords) {
                            recognizeInMemory(id, sound, tailStart, allText, allWords, deviceUid)
                        }
                    }.isSuccess
                    if (!usedStreamed) {
                        allText.clear()
                        allWords.clear()
                    }
                }
            }
            if (!usedStreamed) {
                conditioned = recognizeInMemory(id, sound, 0, allText, allWords, deviceUid)
            }

            val raw = allText.toString().trim()
            val voice = if (raw.isEmpty()) {
                null
            } else {
                followVoice(raw, allWords, total, GHOST_PART_SAMPLES, conditioned, deviceUid, learn = false) { from, to ->
                    WhisperGain.apply(sound.floats(from, to), enabled = settings.state.value.whisperMode)
                }
            }
            val polished = voice?.let {
                runTextPipeline(it.text, it.words, toneStyle = toneStyle, targetPackage = targetPackage)
            }.orEmpty()
            if (voice == null || polished.isBlank()) {
                insert?.invoke("")
                showNotice(Notice.Message(text(R.string.take_nothing_heard)), 2600L)
                return
            }

            val inserted = insert != null &&
                runCatching { insert(if (voice.suppressedAll) "" else polished) }.getOrDefault(false)
            if (!inserted) {
                val take = Take(
                    id = id,
                    createdAtMs = System.currentTimeMillis(),
                    durationSec = duration,
                    text = polished,
                    rawVerbatimText = polished,
                    words = voice.words.map { TimedWord(it.text, it.t0Ms / 1000.0, it.t1Ms / 1000.0) },
                    state = TakeState.WRITTEN,
                    voiceLockSuppressed = voice.suppressedAll,
                    voiceLockPartialFiltered = voice.partial,
                    flags = flags,
                    sourceKind = "ghost",
                )
                _ui.value = _ui.value.copy(ghostResults = listOf(take) + _ui.value.ghostResults)
            }
            if (voice.suppressedAll) {
                showNotice(Notice.Message(text(R.string.notice_voice_lock_ignored)), 2600L)
            } else if (autoCopy) {
                Clipboard.copy(context, polished)
                // The reason the recording ended early stays until it is read.
                if (!memoryFull) showNotice(Notice.Copied, 1800L)
            }
        } catch (_: Throwable) {
            insert?.let { runCatching { it("") } }
            showNotice(Notice.Error(text(R.string.failure_not_written)), durationMs = null)
        } finally {
            sound.wipe()
            ghostMode.buffer.wipe()
            clearProgressAndDraft(id)
            _ui.value = _ui.value.copy(isTranscribing = false, ghostWritingIds = _ui.value.ghostWritingIds - id)
        }
    }

    private suspend fun transcribeTake(
        id: String,
        autoCopy: Boolean,
        streamed: StreamedResult? = null,
        fromMicrophone: Boolean = false,
        deviceUid: String? = null,
        continuationTargetTakeId: String? = null,
        toneStyle: ToneStyle = settings.state.value.toneStyle,
        targetPackage: String? = null,
        ghost: Boolean = false,
    ): String? {
        val take = store.take(id) ?: return null
        val file = store.audioFileFor(take)
        if (file == null || !file.exists()) {
            store.update(id) { it.copy(state = TakeState.FAILED, failure = TakeFailure.RECORDING_MISSING) }
            return null
        }

        _ui.value = _ui.value.copy(isTranscribing = true)
        return try {
            val loadedSamples = withContext(Dispatchers.IO) { WavFile.readAsFloats(file) }
            val samples = if (fromMicrophone && settings.state.value.whisperMode) {
                WhisperGain.apply(loadedSamples, enabled = true)
            } else {
                loadedSamples
            }
            if (samples.isEmpty()) {
                store.update(id) { it.copy(state = TakeState.SILENT) }
                return ""
            }

            val allText = StringBuilder()
            val allWords = mutableListOf<NativeTimedWord>()
            val speakerCond = if (fromMicrophone) speakerConditioning(samples, deviceUid) else null

            var usedStreamed = false
            var usedSpeakerConditioning = false
            if (streamed != null && !streamed.failed && streamed.texts.isNotEmpty() &&
                streamed.texts.size == streamed.sampleCounts.size
            ) {
                val (kept, tailStart) = NativeBridge.tailStart(
                    samples.size,
                    streamed.sampleCounts.toIntArray(),
                    // A 2.76 s ending can decode blank without the previous phrase.
                    3 * WavFile.SAMPLE_RATE,
                )
                if (tailStart <= samples.size) {
                    val tailOk = runCatching {
                        usedSpeakerConditioning = streamed.appendTo(
                            samples.size, kept, tailStart, allText, allWords,
                        ) {
                            recognizeRange(id, samples, tailStart, allText, allWords, speakerCond)
                        }
                    }.isSuccess
                    if (tailOk) {
                        usedStreamed = true
                    } else {
                        allText.clear()
                        allWords.clear()
                    }
                }
            }

            if (!usedStreamed) {
                usedSpeakerConditioning = recognizeRange(
                    id,
                    samples,
                    0,
                    allText,
                    allWords,
                    speakerCond = speakerCond,
                )
            }

            val raw = allText.toString().trim()
            if (raw.isEmpty()) {
                store.update(id) { it.copy(state = TakeState.SILENT, text = "", words = emptyList()) }
                return ""
            }

            val voice = if (fromMicrophone) {
                followVoice(
                    raw, allWords, samples.size, samples.size, usedSpeakerConditioning, deviceUid, learn = true,
                ) { _, _ -> samples }
            } else {
                FollowedVoice(raw, allWords)
            }
            val effectiveWords = voice.words
            val suppressedAll = voice.suppressedAll
            val partialFiltered = voice.partial

            val polished = runTextPipeline(
                voice.text,
                effectiveWords,
                toneStyle = toneStyle,
                targetPackage = targetPackage,
            )
            if (polished.isBlank()) {
                store.update(id) { it.copy(state = TakeState.SILENT, text = "", words = emptyList()) }
                return ""
            }

            val timedWords = effectiveWords.map {
                TimedWord(text = it.text, startSec = it.t0Ms / 1000.0, endSec = it.t1Ms / 1000.0)
            }

            // Rolling Ramble continuation: the words and the sound of the new part join the target take.
            // If they cannot be joined, the part goes on below as a take of its own.
            val merged = if (continuationTargetTakeId != null && !ghostMode.isActive.value && !suppressedAll) {
                store.audioFileFor(take)?.let { audio ->
                    RollingRambleManager.appendSegmentToTake(
                        store = store,
                        takeId = continuationTargetTakeId,
                        segmentText = polished,
                        segmentWords = timedWords,
                        segmentDurationSec = take.durationSec,
                        segmentFlags = take.flags,
                        segmentAudio = audio,
                    )
                }
            } else {
                null
            }
            if (merged != null) {
                store.delete(id)
                _ui.value = _ui.value.copy(
                    stageResult = merged,
                    lastDictationSummary = merged.createdAtMs to merged.text,
                )
                statsStore.recordTake(
                    wordCount = RambleStatsStore.countWords(polished),
                    speakingSeconds = take.durationSec,
                    noisyRescue = settings.state.value.whisperMode,
                    voiceLockRescue = partialFiltered,
                    ghostModeActive = ghostMode.isActive.value,
                )
                maybeExportToVault(merged)
                if (autoCopy) {
                    Clipboard.copy(context, polished)
                    showNotice(Notice.Copied, 1800L)
                } else {
                    showKeptBadge(merged.id)
                }
                return polished
            }

            store.update(id) {
                it.copy(
                    text = polished,
                    rawVerbatimText = polished,
                    words = timedWords,
                    state = TakeState.WRITTEN,
                    failure = null,
                    voiceLockSuppressed = suppressedAll,
                    voiceLockPartialFiltered = partialFiltered && !suppressedAll,
                )
            }

            val limit = settings.state.value.maxTakesLimit
            if (limit > 0) store.enforceLimit(limit)
            val finishedTake = store.take(id)
            if (finishedTake != null && !suppressedAll) {
                statsStore.recordTake(
                    wordCount = RambleStatsStore.countWords(polished),
                    speakingSeconds = finishedTake.durationSec,
                    noisyRescue = fromMicrophone && settings.state.value.whisperMode,
                    voiceLockRescue = partialFiltered,
                    ghostModeActive = ghost || ghostMode.isActive.value,
                )
                if (!ghost) maybeExportToVault(finishedTake)
            }
            if (finishedTake != null && fromMicrophone) {
                _ui.value = _ui.value.copy(
                    stageResult = finishedTake,
                    lastDictationSummary = if (!suppressedAll) {
                        finishedTake.createdAtMs to polished
                    } else {
                        _ui.value.lastDictationSummary
                    },
                )
            }
            val keep = settings.state.value.keepDictations
            if (keep == KeepDictations.NEVER) {
                // The page a file was opened on, or a take was tried again on, removes it when it is closed.
                if (fromMicrophone) store.delete(id)
            } else if (keep.maxAgeMs != null) {
                store.pruneOlderThan(keep.maxAgeMs)
            }

            if (suppressedAll) {
                showNotice(Notice.Message(text(R.string.notice_voice_lock_ignored)), 2600L)
                return ""
            }

            if (autoCopy) {
                Clipboard.copy(context, polished)
                showNotice(Notice.Copied, 1800L)
            } else {
                showKeptBadge(id)
            }
            polished
        } catch (t: Throwable) {
            store.update(id) {
                it.copy(
                    state = TakeState.FAILED,
                    failure = (t as? RecognitionStopped)?.failure ?: TakeFailure.NOT_WRITTEN,
                )
            }
            null
        } finally {
            clearProgressAndDraft(id)
            _ui.value = _ui.value.copy(isTranscribing = false)
        }
    }

    private companion object {
        /** The most sound of a Ghost take that is taken out of memory at once: three minutes. */
        const val GHOST_PART_SAMPLES = 3 * 60 * WavFile.SAMPLE_RATE
    }

    /** The engine reports how a recognition ended as a status code: "ok", "aborted" or "error". */
    private fun failureOf(status: String): TakeFailure =
        if (status == "aborted") TakeFailure.INTERRUPTED else TakeFailure.NOT_WRITTEN

    private fun maybeExportToVault(take: Take) {
        if (ghostMode.isActive.value) return
        val s = settings.state.value
        if (!s.vaultAutoDropEnabled) return
        val treeUriStr = s.vaultTreeUri ?: return
        val treeUri = runCatching { Uri.parse(treeUriStr) }.getOrNull() ?: return
        val meta = VaultTakeMetadata(
            id = take.id,
            timestampUnixSecs = take.createdAtMs / 1_000L,
            durationSecs = take.durationSec,
            language = AppLanguage.current(context),
            mode = s.toneStyle.key,
            tags = if (take.sourceKind == "voice_note") listOf("voice-note") else emptyList(),
            flags = take.flags,
            audioFileName = take.audioFileName,
        )
        scope.launch(Dispatchers.IO) {
            MarkdownVaultExporter.exportToDocumentTree(
                context = context,
                treeUri = treeUri,
                meta = meta,
                transcript = take.cleanVerbatimText(),
                mode = s.vaultMode,
                ghostModeActive = ghostMode.isActive.value,
            )
        }
    }

    internal fun resolveEffectiveToneStyle(
        selected: ToneStyle,
        targetPackage: String? = null,
    ): ToneStyle = when (selected) {
        ToneStyle.AUTO -> if (targetPackage != null) {
            ToneProfileEngine.resolveAutoStyle(targetPackage)
        } else {
            ToneStyle.AUTO
        }
        else -> selected
    }

    internal fun runTextPipeline(
        raw: String,
        words: List<NativeTimedWord>,
        toneStyle: ToneStyle = settings.state.value.toneStyle,
        targetPackage: String? = null,
        nativeRunner: (String, PipelineConfigInput) -> String = { text, cfg ->
            NativeBridge.processText(text, cfg).text
        },
    ): String {
        val effectiveStyle = resolveEffectiveToneStyle(toneStyle, targetPackage)
        // Literal mode bypasses all text cleanup, filler stripping, spoken
        // corrections, dictionary rewrites, and formatting before the pipeline runs.
        if (effectiveStyle == ToneStyle.LITERAL) {
            return raw
        }
        val s = settings.state.value
        val effectiveProseMode = when (effectiveStyle) {
            ToneStyle.CODE_TERMINAL -> false
            else -> s.proseMode
        }
        val cfg = PipelineConfigInput(
            replacements = wordBook.entries.value.map {
                PipelineReplacementInput(
                    id = it.id,
                    spoken = it.spoken,
                    written = it.written,
                    inflects = it.inflects,
                    noAcousticBoost = it.noAcousticBoost,
                    allowsPhoneticMatching = it.allowsPhoneticMatching,
                )
            },
            snippets = wordBook.snippets.value.map {
                PipelineSnippetInput(id = it.id, trigger = it.trigger, expansion = it.expansion)
            },
            words = words,
            includeStarter = s.includeStarterDictionary,
            proseMode = effectiveProseMode,
            spokenCorrections = s.spokenCorrections,
            allowPressReturn = false,
            toneProfile = if (effectiveStyle == ToneStyle.AUTO) null else effectiveStyle.key,
        )
        return nativeRunner(raw, cfg)
    }

    private fun startMetering() {
        meteringJob?.cancel()
        meteringJob = scope.launch {
            while (isActive && recorder.isRecording) {
                val route = recorder.activeInputDeviceUid
                if (route != null && previousRoute != null && previousRoute != route) {
                    mixedRoutes = true
                    if (requiresMatch && !recordingForIme) {
                        pauseRecording()
                        showNotice(Notice.Message(text(R.string.notice_voice_lock_ignored)), 3000L)
                        break
                    }
                }
                if (route != null) previousRoute = route
                System.arraycopy(levelHistory, 1, levelHistory, 0, levelHistory.size - 1)
                levelHistory[levelHistory.lastIndex] = recorder.level()
                val heights = skyline.hear(levelHistory, System.currentTimeMillis())
                _ui.value = _ui.value.copy(
                    elapsedSec = recorder.durationSeconds,
                    skylineHeights = heights,
                )
                delay(50L)
            }
            if (recorder.ranOutOfMemory && _ui.value.isRecording && !_ui.value.paused) stopAndTranscribe()
        }
    }

    private fun startLivePreview() {
        livePreviewJob?.cancel()
        if (requiresMatch) return
        livePreviewJob = scope.launch(Dispatchers.Default) {
            delay(1_800L)
            while (isActive && recorder.isRecording) {
                val rawSnap = recorder.recentSamples(maxSeconds = 18)
                if (rawSnap.size >= WavFile.SAMPLE_RATE) {
                    val snap = WhisperGain.apply(rawSnap, enabled = settings.state.value.whisperMode)
                    val res = engine.recognize(snap)
                    if (res.status == "ok" && recorder.isRecording && res.text.isNotBlank()) {
                        val preview = runCatching { runTextPipeline(res.text, res.words) }
                            .getOrDefault(res.text.trim())
                        if (preview.isNotBlank() && recorder.isRecording && !requiresMatch) {
                            _ui.value = _ui.value.copy(liveDraft = preview)
                        }
                    }
                }
                delay(2_200L)
            }
        }
    }

    private fun stopMeteringAndPreview() {
        meteringJob?.cancel()
        meteringJob = null
        livePreviewJob?.cancel()
        livePreviewJob = null
    }

    private fun setProgress(id: String, value: Float) {
        val next = _ui.value.progressByTakeId.toMutableMap()
        next[id] = value.coerceIn(0f, 1f)
        _ui.value = _ui.value.copy(progressByTakeId = next)
    }

    private fun setDraft(id: String, text: String) {
        if (requiresMatch) return
        val next = _ui.value.draftsByTakeId.toMutableMap()
        next[id] = text
        _ui.value = _ui.value.copy(draftsByTakeId = next)
    }

    private fun clearProgressAndDraft(id: String) {
        val p = _ui.value.progressByTakeId.toMutableMap().apply { remove(id) }
        val d = _ui.value.draftsByTakeId.toMutableMap().apply { remove(id) }
        _ui.value = _ui.value.copy(progressByTakeId = p, draftsByTakeId = d)
    }

    private fun showKeptBadge(id: String) {
        keptBadgeJob?.cancel()
        _ui.value = _ui.value.copy(recentlyKeptTakeId = id)
        keptBadgeJob = scope.launch {
            delay(1_800L)
            if (_ui.value.recentlyKeptTakeId == id) {
                _ui.value = _ui.value.copy(recentlyKeptTakeId = null)
            }
        }
    }

    private fun showNotice(notice: Notice, durationMs: Long?) {
        noticeJob?.cancel()
        _ui.value = _ui.value.copy(notice = notice)
        if (durationMs != null) {
            noticeJob = scope.launch {
                delay(durationMs)
                if (_ui.value.notice == notice) {
                    _ui.value = _ui.value.copy(notice = null)
                }
            }
        }
    }
}
