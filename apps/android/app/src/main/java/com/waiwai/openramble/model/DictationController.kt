package com.waiwai.openramble.model

import android.content.Context
import android.net.Uri
import android.view.accessibility.AccessibilityManager
import com.waiwai.openramble.R
import com.waiwai.openramble.engine.EngineWork
import com.waiwai.openramble.engine.NativeBridge
import com.waiwai.openramble.engine.NativeSpeakerEmbedder
import com.waiwai.openramble.engine.NativeSpeechSegmenter
import com.waiwai.openramble.engine.NativeThinkingPauses
import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.PipelineConfigInput
import com.waiwai.openramble.engine.PipelineReplacementInput
import com.waiwai.openramble.engine.PipelineSnippetInput
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.system.AudioDecoder
import com.waiwai.openramble.system.AudioImportException
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.CaptureEnd
import com.waiwai.openramble.system.Clipboard
import com.waiwai.openramble.system.MicrophoneQueue
import com.waiwai.openramble.system.RecordingService
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

sealed interface Notice {
    data object Copied : Notice
    data object MicrophoneDenied : Notice
    data object DiscardUndo : Notice
    data object DeleteUndo : Notice
    data class Message(val text: String) : Notice
    data class Error(val text: String) : Notice
}

enum class VoiceLockTeachingFeedback {
    TOO_QUIET,
    TOO_NOISY,
    ANOTHER_VOICE,
    SILENCE,
    MICROPHONE_MISSING,
    NOT_SAVED,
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
    val promptIndex: Int = 0,
    val feedback: VoiceLockTeachingFeedback? = null,
    val microphoneName: String? = null,
)

data class DictationUiState(
    val isRecording: Boolean = false,
    val paused: Boolean = false,
    val isTranscribing: Boolean = false,
    val liveDraft: String = "",
    val progressByTakeId: Map<String, Float> = emptyMap(),
    val draftsByTakeId: Map<String, String> = emptyMap(),
    val recentlyKeptTakeId: String? = null,
    val lastCopiedTakeId: String? = null,
    val stageResult: Take? = null,
    val notice: Notice? = null,
    val kernels: String = "",
    val activeFlags: List<MomentFlag> = emptyList(),
    val continuingTakeId: String? = null,
    val pendingVoiceNoteTakeId: String? = null,
    /** The recording was begun with the voice keyboard. The keyboard ends no other. */
    val fromKeyboard: Boolean = false,
)

/**
 * What changes many times a second while the microphone is open. It is apart from [DictationUiState], so that
 * a sound changes only what shows it, and not every page that knows about recordings.
 */
data class SoundNow(
    val elapsedSec: Double = 0.0,
    /** How loud it is now, 0 to 1. */
    val level: Float = 0f,
    /** The microphone hears. It opens a moment after the recording has begun, and then the sun rises. */
    val isOpen: Boolean = false,
)

/**
 * The text field a voice keyboard dictates into. It is chosen when the recording begins, and gets the words
 * however the recording ends.
 */
class KeyboardField(
    /** The app the field is in. The writing style can depend on it. */
    val app: String?,
    /** Puts the words into the field, and answers whether they got there. */
    val write: (String) -> Boolean,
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
    private val recorder: AudioRecorder = AudioRecorder(),
    /** Where the microphone is opened and closed, one after the other. Without it that happens in place. */
    microphoneThread: CoroutineDispatcher? = null,
    /** The app's own words, in the language the person chose. */
    private val text: (Int) -> String = { id -> AppLanguage.localized(context).getString(id) },
    /** Copies words to the system clipboard. */
    private val copyToClipboard: (String) -> Unit = { Clipboard.copy(context, it) },
) {

    private val _ui = MutableStateFlow(DictationUiState())
    val ui: StateFlow<DictationUiState> = _ui.asStateFlow()

    private val _sound = MutableStateFlow(SoundNow())
    val sound: StateFlow<SoundNow> = _sound.asStateFlow()

    val keptVoices: StateFlow<KeptVoices> = voiceLock.kept
    val voiceLockModelReady: Boolean
        get() = voiceLock.isModelReady
    val activeInputDeviceUid: String?
        get() = recorder.activeInputDeviceUid
    val activeInputDeviceName: String?
        get() = recorder.activeInputDeviceName

    private val _teaching = MutableStateFlow(VoiceLockTeachingUiState())
    val teachingState: StateFlow<VoiceLockTeachingUiState> = _teaching.asStateFlow()
    private var teachingJob: Job? = null

    /** The recorder answers what it hears now. Opening and closing it is asked of [microphone]. */
    private val microphone = MicrophoneQueue(recorder, microphoneThread)

    /** Counts what was asked of [microphone] for dictations. An answer to an earlier ask no longer decides. */
    private var asks = 0

    /**
     * The microphone is open for the recording on the page. Until then the recorder still tells of the one before.
     * It is also open when the recording is paused because a call has the microphone.
     */
    private var isHearing = false

    /** The sound of the voice that is being taught. It is also the owner of the microphone meanwhile. */
    private var lessonSound: File? = null

    /** Begins at once and in place, so that [microphone] is asked in the order of the calls. */
    private fun inOrder(work: suspend CoroutineScope.() -> Unit) {
        scope.launch(start = CoroutineStart.UNDISPATCHED, block = work)
    }

    /** Also a microphone that is still opening is closed, right after it. */
    private fun closeLesson(sound: File? = lessonSound) {
        if (sound == null) return
        if (sound == lessonSound) lessonSound = null
        inOrder {
            microphone.close(sound)
            sound.delete()
        }
    }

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
        closeLesson()
        _teaching.value = VoiceLockTeachingUiState()
    }

    fun stopVoiceLockTeaching() {
        teachingJob?.cancel()
        teachingJob = null
        closeLesson()
        if (_teaching.value.phase != VoiceLockTeachingPhase.COMPLETED) {
            _teaching.value = _teaching.value.copy(phase = VoiceLockTeachingPhase.IDLE)
        }
    }

    /**
     * Actively teaches Voice Lock without requiring the speech model. Captures
     * 16 kHz mono frames, diagnoses quiet/noisy/other voices, and turns Voice Lock
     * on automatically once 12 s are learned. A voice that is known already stays
     * as it is until then.
     */
    fun startVoiceLockTeaching() {
        if (_ui.value.isRecording) return
        teachingJob?.cancel()
        closeLesson()
        val tempFile = File(context.cacheDir, "$TAUGHT${UUID.randomUUID()}.wav")
        lessonSound = tempFile
        teachingJob = scope.launch {
            val pendingLock = Any()
            val pending = ArrayList<Float>(WavFile.SAMPLE_RATE * 4)

            try {
                val isOpen = microphone.open(tempFile, tempFile) { frame ->
                    synchronized(pendingLock) {
                        for (s in frame) pending.add(s)
                    }
                }
                if (!isOpen) {
                    _teaching.value = VoiceLockTeachingUiState(
                        phase = VoiceLockTeachingPhase.IDLE,
                        feedback = VoiceLockTeachingFeedback.MICROPHONE_MISSING,
                    )
                    return@launch
                }
                val deviceUid = recorder.activeInputDeviceUid
                val lesson = voiceLock.beginLesson(deviceUid)
                val teaching = coroutineContext.job
                val required = VoiceLockGate.DEFAULT_REQUIRED_ENROLLED_SECONDS
                var promptIndex = 0
                var feedback: VoiceLockTeachingFeedback? = null
                var lastVoicedMs = System.currentTimeMillis()
                val piece = VoiceLockLessonPiece()

                _teaching.value = VoiceLockTeachingUiState(
                    phase = VoiceLockTeachingPhase.LISTENING,
                    enrolledSeconds = lesson.seconds.coerceAtMost(required),
                    requiredSeconds = required,
                    promptIndex = promptIndex,
                    feedback = null,
                    microphoneName = recorder.activeInputDeviceName,
                )

                while (isActive) {
                    delay(60L)
                    if (!recorder.isRecording || recorder.awayMs > 0L) {
                        _teaching.value = _teaching.value.copy(
                            phase = VoiceLockTeachingPhase.IDLE,
                            feedback = VoiceLockTeachingFeedback.MICROPHONE_MISSING,
                        )
                        return@launch
                    }
                    val level = recorder.level()
                    _sound.value = SoundNow(level = level)
                    val nowMs = System.currentTimeMillis()
                    if (level > Loudness.VOICE) {
                        lastVoicedMs = nowMs
                        if (feedback == VoiceLockTeachingFeedback.SILENCE) feedback = null
                    } else if (nowMs - lastVoicedMs >= 6_000L) {
                        feedback = VoiceLockTeachingFeedback.SILENCE
                        synchronized(pendingLock) { pending.clear() }
                        piece.beginAnew()
                    }

                    _teaching.value = VoiceLockTeachingUiState(
                        phase = VoiceLockTeachingPhase.LISTENING,
                        enrolledSeconds = lesson.seconds.coerceAtMost(required),
                        requiredSeconds = required,
                        promptIndex = promptIndex,
                        feedback = feedback,
                        microphoneName = recorder.activeInputDeviceName,
                    )

                    val chunk: FloatArray? = synchronized(pendingLock) {
                        if (pending.size >= piece.seconds * WavFile.SAMPLE_RATE) {
                            val arr = FloatArray(pending.size) { pending[it] }
                            pending.clear()
                            arr
                        } else {
                            null
                        }
                    }
                    if (chunk == null || !voiceLock.isModelReady) continue

                    val activeUid = recorder.activeInputDeviceUid ?: deviceUid
                    // A voice that has been kept is always turned on, even when the page closes just then.
                    val result = withContext(NonCancellable + Dispatchers.Default) {
                        voiceLock.teach(lesson, chunk, activeUid, isWanted = { teaching.isActive })
                    }
                    val known = result is VoiceLockEnrollResult.Accepted && result.profile.isReady
                    if (known) settings.setVoiceLockEnabled(true)
                    ensureActive()
                    if ((result as? VoiceLockEnrollResult.Rejected)?.reason == VoiceLockEnrollmentRejection.TOO_SHORT) {
                        // A breath between two lines: what was said before it still counts.
                        if (piece.isKeptWithTooLittleVoice()) {
                            synchronized(pendingLock) { pending.addAll(0, chunk.asList()) }
                        }
                    } else {
                        piece.beginAnew()
                    }
                    when (result) {
                        is VoiceLockEnrollResult.Accepted -> {
                            feedback = null
                            promptIndex = (promptIndex + 1) % 4
                            if (known) {
                                _teaching.value = VoiceLockTeachingUiState(
                                    phase = VoiceLockTeachingPhase.COMPLETED,
                                    enrolledSeconds = required,
                                    requiredSeconds = required,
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
                        VoiceLockEnrollResult.NotSaved -> {
                            _teaching.value = _teaching.value.copy(
                                phase = VoiceLockTeachingPhase.IDLE,
                                feedback = VoiceLockTeachingFeedback.NOT_SAVED,
                            )
                            return@launch
                        }
                    }
                }
            } finally {
                // A dictation may have taken the microphone over by now, and keeps it.
                closeLesson(tempFile)
            }
        }
    }

    fun clearStageResult() {
        waitingResultId = null
        if (_ui.value.stageResult != null) {
            _ui.value = _ui.value.copy(stageResult = null)
        }
    }

    /** Whether this choice deletes dictations that are here now. */
    fun deletesDictations(keeping: KeepDictations, nowMs: Long = System.currentTimeMillis()): Boolean {
        val maxAge = keeping.maxAgeMs ?: return false
        if (keeping == settings.state.value.keepDictations) return false
        if (keeping == KeepDictations.NEVER) {
            val hasPending = synchronized(pendingDeliveries) {
                pendingDeliveries.values.any { it.state == DeliveryState.ALIVE }
            }
            val hasClosingDiscard = synchronized(closingDiscards) { closingDiscards.isNotEmpty() }
            return store.takes.value.any { it.id != activeTakeId } ||
                _ui.value.stageResult != null ||
                pendingDiscard != null ||
                hasPending ||
                hasClosingDiscard
        }
        return store.takes.value.any {
            it.state != TakeState.WRITING && it.id != activeTakeId && it.createdAtMs < nowMs - maxAge
        }
    }

    fun applyRetention(nowMs: Long = System.currentTimeMillis()) {
        val keep = settings.state.value.keepDictations
        if (keep == KeepDictations.NEVER) {
            clearAllTakes()
            return
        }
        val maxAge = keep.maxAgeMs
        if (maxAge != null) {
            store.pruneOlderThan(maxAge, nowMs)
        }
    }

    /** Deletes a dictation at once. For a moment [undoDelete] brings it back with everything it had. */
    fun deleteTake(id: String) {
        // Single deletion stops delivery permanently; Undo restores the row, not the delivery.
        synchronized(pendingDeliveries) {
            pendingDeliveries[id]?.state = DeliveryState.DELETED_ALONE
        }
        if (_ui.value.stageResult?.id == id) {
            waitingResultId = null
            _ui.value = _ui.value.copy(stageResult = null)
        }
        if (!store.remove(id)) return
        val time = undoTime()
        showNotice(Notice.DeleteUndo, time)
        deleteJob?.cancel()
        deleteJob = scope.launch {
            delay(time)
            store.forgetRemoved()
        }
    }

    fun undoDelete() {
        deleteJob?.cancel()
        store.putBack()
        clearNotice()
    }

    /** Long enough to be seen and tapped, and longer for a person who told Android that they need more time. */
    private fun undoTime(): Long = runCatching {
        context.getSystemService(AccessibilityManager::class.java).getRecommendedTimeoutMillis(
            UNDO_MS,
            AccessibilityManager.FLAG_CONTENT_TEXT or AccessibilityManager.FLAG_CONTENT_CONTROLS,
        )
    }.getOrDefault(UNDO_MS).toLong()

    fun clearAllTakes() {
        deleteJob?.cancel()
        deleteJob = null
        finalizePendingDiscard()
        if (_ui.value.notice == Notice.DeleteUndo || _ui.value.notice == Notice.DiscardUndo) {
            clearNotice()
        }
        val keepReadingIds = HashSet<String>()
        val extraFiles = ArrayList<File>()
        synchronized(pendingDeliveries) {
            for ((id, delivery) in pendingDeliveries) {
                if (delivery.state == DeliveryState.ALIVE) {
                    delivery.state = DeliveryState.DELETED_ALL
                    keepReadingIds += id
                    extraFiles += delivery.audioFile
                }
            }
        }
        synchronized(closingDiscards) {
            for (discard in closingDiscards.values) {
                discard.cleared = true
                extraFiles += discard.audioFile
            }
        }
        store.clearAll(
            keepReading = keepReadingIds,
            extraFiles = extraFiles,
            keepHeld = activeTakeId != null,
        )
        if (activeTakeId == null) recorder.clearPreviewIfIdle()
        continuationTargetId = null
        waitingResultId = null
        _ui.value = _ui.value.copy(
            stageResult = null,
            continuingTakeId = null,
            lastCopiedTakeId = null,
            recentlyKeptTakeId = null,
            pendingVoiceNoteTakeId = null,
            progressByTakeId = emptyMap(),
            draftsByTakeId = emptyMap(),
        )
    }

    /** With "Never", words written again on a take's own page go when the page is closed, not before. */
    fun closeTakePage(id: String) {
        if (settings.state.value.keepDictations != KeepDictations.NEVER || _ui.value.continuingTakeId == id) return
        if (store.take(id)?.let { it.state == TakeState.WRITTEN && !it.voiceLockSuppressed } == true) store.delete(id)
    }

    init {
        val start = System.currentTimeMillis()
        store.open {
            deleteCopies(before = start)
            store.recoverUnlisted()
            if (settings.state.value.keepDictations == KeepDictations.NEVER) forgetWhatIsDone() else applyRetention()
        }
    }

    /** The app is closed. With "Never" a dictation without words, or in another voice, stays only until then. */
    fun onClosed() {
        clearStageResult()
        if (settings.state.value.keepDictations == KeepDictations.NEVER) forgetWhatIsDone()
    }

    /** What was never written or never read still needs the person. */
    private fun forgetWhatIsDone() = deleteWhere {
        !(it.state == TakeState.WRITING || it.unseen && it.hasWords || hasSoundToWrite(it) || it.id == continuationTargetId)
    }

    private fun deleteWhere(isDone: (Take) -> Boolean) =
        store.delete(store.takes.value.filter(isDone).mapTo(HashSet()) { it.id })

    /** Copies of an opened file, and of a voice being taught, that Android left behind when it ended the app. */
    private fun deleteCopies(before: Long) {
        context.cacheDir.listFiles { file ->
            COPIES.any(file.name::startsWith) && file.lastModified() < before
        }?.forEach { it.delete() }
    }

    /** Whether the page is on the screen. Words that come while it is not wait in the list with "Never". */
    var isOnScreen = false
        set(value) {
            field = value
            if (!value && teachingJob?.isActive == true) stopVoiceLockTeaching()
            endWithoutScreen()
        }

    /** Android did not let the recording go on without the page. */
    private var needsScreen = false

    /** Android refused the notification that lets a recording go on in other apps. */
    fun onNotificationRefused() {
        needsScreen = true
        endWithoutScreen()
    }

    /** Without the page Android would only record silence, and could end the app: what was heard until now is written. */
    private fun endWithoutScreen() {
        val ui = _ui.value
        if (needsScreen && !isOnScreen && ui.isRecording && !ui.paused && keyboardField == null) {
            finish(CaptureEnd.MICROPHONE_STOPPED)
        }
    }

    private fun startService() {
        needsScreen = false
        if (!RecordingService.start(context)) onNotificationRefused()
    }

    private fun hasSoundToWrite(take: Take): Boolean =
        take.state == TakeState.FAILED && store.audioFileFor(take) != null

    /**
     * With "Never", writes the recordings that were cut off when Android ended the app, once the model is open.
     * Their words wait in the list. One that Android ends again is left to the person.
     */
    fun writeWhatWasCutOff() {
        scope.launch {
            store.ready.first { it }
            opening?.join()
            if (settings.state.value.keepDictations != KeepDictations.NEVER || !engine.isReady) return@launch
            for (id in store.takes.value.map { it.id }) {
                if (store.take(id)?.let { !it.unseen && hasSoundToWrite(it) } != true) continue
                store.update(id) { it.copy(state = TakeState.WRITING, failure = null, unseen = true) }
                transcribeTake(id, autoCopy = false, waits = true)
            }
        }
    }

    /** The person has the words of [id]. With "Never" nobody needs them here any more. */
    private fun handedOver(id: String) {
        if (settings.state.value.keepDictations == KeepDictations.NEVER) {
            store.delete(id)
        } else {
            store.update(id) { it.copy(unseen = false) }
        }
    }

    @Volatile
    private var activeTakeId: String? = null
    private var activeAudioFile: File? = null

    private enum class DeliveryState {
        ALIVE,
        DELETED_ALONE,
        DELETED_ALL,
    }

    /**
     * Owns one stopped microphone dictation's delivery from the closed microphone to its end.
     * Single deletion moves [state] permanently to [DeliveryState.DELETED_ALONE] (Undo restores
     * the row, not the delivery). "Delete all" moves [DeliveryState.ALIVE] deliveries to
     * [DeliveryState.DELETED_ALL] so accepted words still reach the person once while nothing stays.
     */
    private class PendingDelivery(
        val id: String,
        val audioFile: File,
        val autoCopy: Boolean,
        val field: KeyboardField?,
        var take: Take? = null,
        var state: DeliveryState = DeliveryState.ALIVE,
    )

    private val pendingDeliveries = HashMap<String, PendingDelivery>()

    /** The ID of a memory-only waiting [DictationUiState.stageResult] after "Delete all", taken once. */
    private var waitingResultId: String? = null

    private class ClosingDiscard(
        val audioFile: File,
        var cleared: Boolean = false,
    )

    private val closingDiscards = HashMap<String, ClosingDiscard>()

    private fun deliveryState(id: String): DeliveryState =
        synchronized(pendingDeliveries) { pendingDeliveries[id]?.state ?: DeliveryState.ALIVE }

    private fun stateOf(delivery: PendingDelivery?): DeliveryState =
        if (delivery == null) DeliveryState.ALIVE else synchronized(pendingDeliveries) { delivery.state }

    /** Where the words of this recording go, when it was begun with the voice keyboard. */
    private var keyboardField: KeyboardField? = null

    /** One part after the other joins the dictation it continues. */
    internal val joining = Mutex()

    /** Whose work the throwaway preview is, for [SpeechEngine.abortWorkOf]. */
    private val previewWork = Any()

    /** A preview was cut short, and nothing has been shown since. */
    @Volatile
    private var draftIsLate = false

    /** The opening of an installed speech model when the app starts. A recording can begin before it is done. */
    var opening: Job? = null
    private var meteringJob: Job? = null
    private var livePreviewJob: Job? = null
    private var liveStream: LiveSegmentStream? = null
    private var noticeJob: Job? = null
    private var beingWritten = 0
    private var keptBadgeJob: Job? = null
    private var discardJob: Job? = null
    private var deleteJob: Job? = null
    private var pendingDiscard: PendingDiscard? = null

    private data class PendingDiscard(
        val id: String,
        val file: File,
        val durationSec: Double,
        val deviceUid: String?,
        val liveDraft: String,
    )

    /** What the recording [id] needs of the engine while it goes on. */
    private inner class StreamEngine(private val id: String) : LiveSegmentStream.Engine {
        override suspend fun recognize(samples: FloatArray, work: EngineWork): RecognizeResult {
            opening?.join()
            val voice = speakerConditioning(samples, recorder.activeInputDeviceUid)
            NativeBridge.raise(samples, NativeBridge.quietGain(samples))
            return engine.recognize(samples, voice?.first, voice?.second, owner = work)
        }

        override fun callOff(work: EngineWork) = engine.callOff(work)

        override suspend fun isQuietAfter(samples: FloatArray, cut: Int) = engine.isQuietAfter(samples, cut)

        override fun makeRoom(forPhrase: Boolean) {
            if (forPhrase) {
                // Stop rolling preview once real pause-bounded streaming takes over.
                livePreviewJob?.cancel()
                livePreviewJob = null
            }
            // One that runs now would hold this up for as long as it takes. But on a slow phone every one could end
            // like that, at one pause after the other, and nobody would see a word: the next one is let through.
            if (forPhrase || !draftIsLate) engine.abortWorkOf(previewWork)
        }

        override suspend fun show(recognized: StreamedResult) {
            if (requiresMatch) return
            val text = StringBuilder()
            val words = mutableListOf<NativeTimedWord>()
            recognized.appendTo(recognized.samples, recognized.texts.size, recognized.samples, text, words) { false }
            showLiveDraft(id, text.toString(), words)
        }
    }

    private fun listenForPhrases(id: String): LiveSegmentStream {
        val segmenter = NativeSpeechSegmenter(WavFile.SAMPLE_RATE)
        return LiveSegmentStream(
            scope, StreamEngine(id), segmenter::observe, segmenter::close,
            pauses = runCatching { NativeThinkingPauses() }.getOrNull(),
        )
    }

    /**
     * [text] and its [words] without the full stops of thinking pauses. What nobody has heard again yet, from the
     * sample [from] and the word [firstWord] on, is heard now, for [PAUSE_PATIENCE_MS] at most.
     */
    private suspend fun settlePauses(
        pauses: ThinkingPauses,
        text: String,
        words: List<NativeTimedWord>,
        sound: LongSound,
        from: Int,
        firstWord: Int,
        deviceUid: String?,
    ): Pair<String, List<NativeTimedWord>> {
        if (sound.samples - from <= LONGEST_END) {
            val offset = from * 1000L / WavFile.SAMPLE_RATE
            val end = words.drop(firstWord).map { it.copy(t0Ms = it.t0Ms - offset, t1Ms = it.t1Ms - offset) }
            pauses.hear(end, sound.read(from, sound.samples), from, isKept = false)
        }
        val work = EngineWork()
        coroutineScope {
            val limit = launch {
                delay(PAUSE_PATIENCE_MS)
                engine.callOff(work)
            }
            pauses.listen({ !work.isOver }) { samples ->
                val voice = speakerConditioning(samples, deviceUid)
                NativeBridge.raise(samples, NativeBridge.quietGain(samples))
                engine.recognize(samples, voice?.first, voice?.second, owner = work)
            }
            limit.cancel()
        }
        return pauses.settled(text, words) ?: (text to words)
    }

    /** Recognition ended without words; [failure] says whether it was cut short or went wrong. */
    private open class RecognitionStopped(val failure: TakeFailure) : Exception()
    private class MissingSpeech(failure: TakeFailure) : RecognitionStopped(failure)

    suspend fun onModelReady(file: File?) {
        if (file == null) {
            engine.close()
            _ui.value = _ui.value.copy(kernels = "")
            return
        }
        runCatching {
            engine.open(file, threads = 0)
            // Before anybody's words are recognized: without it one that they taught could be lost.
            tellEngine()
            _ui.value = _ui.value.copy(kernels = engine.lastKernels.ifEmpty { NativeBridge.processorKernels() })
        }.onFailure {
            showNotice(Notice.Error(text(R.string.notice_model_not_opened)), 4000L)
        }.getOrThrow()
    }

    // A second edit must not be overwritten by the first one finishing late.
    private val vocabularyUpdate = Mutex()

    fun syncVocabulary() {
        scope.launch {
            runCatching { tellEngine() }.onFailure {
                showNotice(Notice.Error(text(R.string.notice_model_not_opened)), 4000L)
            }
        }
    }

    private suspend fun tellEngine() = vocabularyUpdate.withLock {
        if (engine.isReady) {
            wordBook.load()
            engine.setVocabulary(wordBook.acousticVocabulary())
            engine.setTaught(ownReplacements(), ownSnippets(), ownNames.known)
            engine.setLanguages(AppLanguage.deviceTags(context))
        }
    }

    private fun ownReplacements() = wordBook.entries.value.map {
        PipelineReplacementInput(
            id = it.id,
            spoken = it.spoken,
            written = it.written,
            inflects = it.inflects,
            noAcousticBoost = it.noAcousticBoost,
            allowsPhoneticMatching = it.allowsPhoneticMatching,
        )
    }

    private fun ownSnippets() = wordBook.snippets.value.map {
        PipelineSnippetInput(id = it.id, trigger = it.trigger, expansion = it.expansion)
    }

    private var continuationTargetId: String? = null
    private val requiresMatch: Boolean
        get() = settings.state.value.voiceLockEnabled && voiceLock.knowsVoice

    fun dropMomentFlag(label: String? = null): MomentFlag? {
        if (!_ui.value.isRecording) return null
        val seconds = if (isHearing) recorder.durationSeconds else _sound.value.elapsedSec
        val offsetMs = (seconds * 1000.0).toLong().coerceAtLeast(0L)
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
        // A recording that already runs belongs to another take.
        if (_ui.value.isRecording || store.take(takeId) == null) return false
        continuationTargetId = takeId
        val started = startRecording()
        if (!started) {
            continuationTargetId = null
        } else if (_ui.value.isRecording) {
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

    // A hold ends the actual AudioRecord session. Keep the completed WAV and
    // append new PCM on resume, however long the pause was.
    fun pauseRecording() {
        if (!_ui.value.isRecording || _ui.value.paused || keyboardField != null) return
        val id = activeTakeId ?: return
        stopMeteringAndPreview()
        liveStream?.cancel()
        liveStream = null
        _sound.value = SoundNow(elapsedSec = if (isHearing) recorder.durationSeconds else _sound.value.elapsedSec)
        isHearing = false
        RecordingService.stop(context)
        _ui.value = _ui.value.copy(paused = true)
        val ask = ++asks
        inOrder {
            val heard = microphone.pause(id)
            // It has ended meanwhile, and its end takes the sound.
            if (activeTakeId != id || heard.file == null) return@inOrder
            store.hold(
                Take(
                    id = id,
                    durationSec = heard.seconds,
                    audioFileName = heard.file.name,
                    flags = _ui.value.activeFlags,
                    state = TakeState.WRITING,
                ),
            )
            if (ask == asks) _sound.value = SoundNow(elapsedSec = heard.seconds)
        }
    }

    fun resumeRecording() {
        if (!_ui.value.paused) return
        // A call has the microphone, and it comes back by itself.
        if (isHearing) return showNotice(Notice.Error(text(R.string.notice_microphone_failed)), 3200L)
        val id = activeTakeId ?: return
        _ui.value = _ui.value.copy(paused = false)
        val ask = ++asks
        inOrder {
            val isOpen = microphone.resume(id)
            if (ask == asks) {
                if (isOpen) {
                    listen()
                } else {
                    // What was heard before the pause is still there.
                    RecordingService.stop(context)
                    _ui.value = _ui.value.copy(paused = true)
                }
            }
            if (!isOpen) showNotice(Notice.Error(text(R.string.notice_microphone_failed)), 3200L)
        }
        if (_ui.value.isRecording && !_ui.value.paused) startService()
    }

    /** The microphone is open, and nobody has asked for anything else since. */
    private fun listen() {
        isHearing = true
        startMetering()
        startLivePreview()
    }

    /** [field] is where the voice keyboard wants the words. Without one they are for the app. */
    fun startRecording(field: KeyboardField? = null): Boolean {
        if (_ui.value.isRecording) return true
        if (!engine.isReady && opening?.isActive != true) {
            showNotice(Notice.Message(text(R.string.notice_model_getting_ready)), 2400L)
            return false
        }
        if (teachingJob?.isActive == true) stopVoiceLockTeaching()
        finalizePendingDiscard()
        if (settings.state.value.keepDictations == KeepDictations.NEVER) {
            // Words written again from the list have been read by now.
            deleteWhere { it.state == TakeState.WRITTEN && !it.unseen && !it.voiceLockSuppressed && it.id != continuationTargetId }
        }

        val id = UUID.randomUUID().toString()
        val stream = runCatching { listenForPhrases(id) }.getOrNull()
        val wavFile = store.newAudioFile(id)
        liveStream = stream
        activeTakeId = id
        activeAudioFile = wavFile
        keyboardField = field

        _ui.value = _ui.value.copy(
            isRecording = true,
            paused = false,
            liveDraft = "",
            notice = null,
            activeFlags = emptyList(),
            fromKeyboard = field != null,
        )
        _sound.value = SoundNow()

        val shownBefore = _ui.value.stageResult
        val ask = ++asks
        inOrder {
            if (!microphone.open(id, wavFile, stream?.let { s -> { frame -> s.onFrame(frame) } })) {
                if (activeTakeId == id) forgetUnopened()
                showNotice(Notice.Error(text(R.string.notice_microphone_failed)), 3200L)
                return@inOrder
            }
            // With "Never" words are only here. Those from before go now that there is a recording, and no others.
            if (_ui.value.stageResult === shownBefore) clearStageResult()
            if (ask == asks) listen()
        }
        val isBegun = activeTakeId == id
        // Now, while the person looks at the app: Android refuses it to an app that is left. And after the microphone
        // was asked to open, because without the service the recording can end right here.
        if (isBegun && field == null) startService()
        return isBegun
    }

    /** The microphone did not open for this recording, so there is none. */
    private fun forgetUnopened() {
        asks++
        stopMeteringAndPreview()
        liveStream?.cancel()
        liveStream = null
        if (keyboardField == null) RecordingService.stop(context)
        activeTakeId = null
        activeAudioFile = null
        continuationTargetId = null
        keyboardField = null
        _ui.value = _ui.value.copy(
            isRecording = false,
            paused = false,
            activeFlags = emptyList(),
            continuingTakeId = null,
            fromKeyboard = false,
        )
        _sound.value = SoundNow()
    }

    /** Ends the recording, whoever asks for it, and writes it down. */
    fun stopAndTranscribe() = finish(brokenOff = null)

    private fun finish(brokenOff: CaptureEnd?) {
        if (!_ui.value.isRecording) return
        stopMeteringAndPreview()
        val stream = liveStream
        liveStream = null
        // Only a throwaway preview is cut short. A finished phrase is still
        // written, and so is an earlier dictation or a file.
        engine.abortWorkOf(previewWork)

        val id = activeTakeId ?: UUID.randomUUID().toString()
        val field = keyboardField
        val targetContinueId = continuationTargetId
        val capturedFlags = _ui.value.activeFlags
        val lastDraft = _ui.value.liveDraft
        val endedAtMs = System.currentTimeMillis()
        val autoCopy = field == null && settings.state.value.autoCopy
        val expectedAudio = activeAudioFile

        asks++
        isHearing = false
        activeTakeId = null
        activeAudioFile = null
        continuationTargetId = null
        keyboardField = null

        val delivery = expectedAudio?.let {
            PendingDelivery(id = id, audioFile = it, autoCopy = autoCopy, field = field)
        }
        if (delivery != null) {
            synchronized(pendingDeliveries) { pendingDeliveries[id] = delivery }
        }

        if (field == null) {
            RecordingService.stop(context)
        }

        // It is being written from now on, not only when the microphone has closed.
        beingWritten++
        _ui.value = _ui.value.copy(
            isRecording = false,
            paused = false,
            isTranscribing = true,
            liveDraft = "",
            activeFlags = emptyList(),
            continuingTakeId = null,
            fromKeyboard = false,
        )
        _sound.value = SoundNow()

        inOrder {
            var wavFile: File? = null
            var closed = false
            try {
                val heard = microphone.close(id)
                wavFile = heard.file
                closed = true
                val stateNow = stateOf(delivery)
                if (wavFile == null || !wavFile.exists() || heard.seconds < MicrophoneBreak.SHORTEST_SEC) {
                    stream?.cancel()
                    store.release()
                    if (stateNow != DeliveryState.DELETED_ALL) wavFile?.delete()
                    endWriting()
                    if (stateNow == DeliveryState.ALIVE) {
                        when {
                            brokenOff != null -> showBrokenOff(brokenOff, R.string.notice_microphone_failed)
                            // Without a file it never opened, and that has been said.
                            wavFile != null -> showNotice(Notice.Message(text(R.string.notice_too_short)), 1800L)
                        }
                    }
                    return@inOrder
                }

                val take = Take(
                    id = id,
                    createdAtMs = endedAtMs,
                    durationSec = heard.seconds,
                    audioFileName = wavFile.name,
                    flags = capturedFlags,
                    state = TakeState.WRITING,
                )
                synchronized(pendingDeliveries) { delivery?.take = take }
                val stateAfterClose = stateOf(delivery)
                if (stateAfterClose == DeliveryState.ALIVE) store.add(take)
                store.release()
                if (stateAfterClose == DeliveryState.ALIVE && lastDraft.isNotBlank()) {
                    setDraft(id, lastDraft)
                }
                if (stateAfterClose == DeliveryState.ALIVE && brokenOff != null) {
                    showBrokenOff(brokenOff, R.string.notice_microphone_stopped)
                }

                val streamed = stream?.finish()
                endWriting()
                transcribeTake(
                    id,
                    autoCopy = autoCopy,
                    streamed = streamed,
                    deviceUid = heard.deviceUid,
                    continuationTargetTakeId = targetContinueId,
                    targetPackage = field?.app,
                    waits = field != null,
                    delivery = delivery,
                )
                streamed?.pauses?.close()
            } finally {
                val removed = synchronized(pendingDeliveries) { pendingDeliveries.remove(id) }
                if (removed?.state == DeliveryState.DELETED_ALL && closed) {
                    store.deleteLater(wavFile ?: removed.audioFile)
                }
            }
        }
    }

    fun discardRecording() {
        if (!_ui.value.isRecording) return
        stopMeteringAndPreview()
        engine.abortWorkOf(previewWork)
        liveStream?.cancel()
        liveStream = null
        val id = activeTakeId ?: UUID.randomUUID().toString()
        val expectedAudio = activeAudioFile
        val wasIme = keyboardField != null
        val lastDraft = _ui.value.liveDraft
        val ask = ++asks
        isHearing = false
        activeTakeId = null
        activeAudioFile = null
        continuationTargetId = null
        keyboardField = null
        if (!wasIme) {
            RecordingService.stop(context)
        }
        _ui.value = _ui.value.copy(
            isRecording = false,
            paused = false,
            liveDraft = "",
            activeFlags = emptyList(),
            continuingTakeId = null,
            fromKeyboard = false,
        )
        _sound.value = SoundNow()
        finalizePendingDiscard()
        val closing = expectedAudio?.let { ClosingDiscard(it) }
        if (closing != null) {
            synchronized(closingDiscards) { closingDiscards[id] = closing }
        }
        inOrder {
            try {
                val heard = microphone.close(id)
                val wavFile = heard.file
                val cleared = closing != null && synchronized(closingDiscards) { closing.cleared }
                // The next recording ends the time to undo, also when it was quicker than the microphone.
                if (cleared) {
                    (wavFile ?: closing?.audioFile)?.let(store::deleteLater)
                } else if (!wasIme && ask == asks && wavFile != null && wavFile.exists() && heard.seconds >= MicrophoneBreak.SHORTEST_SEC) {
                    pendingDiscard = PendingDiscard(
                        id = id,
                        // Android may end the app before the time to undo is over.
                        file = store.setAside(wavFile),
                        durationSec = heard.seconds,
                        deviceUid = heard.deviceUid,
                        liveDraft = lastDraft,
                    )
                    val time = undoTime()
                    showNotice(Notice.DiscardUndo, time)
                    discardJob = scope.launch {
                        delay(time)
                        finalizePendingDiscard()
                    }
                } else {
                    wavFile?.delete()
                }
                store.release()
            } finally {
                if (closing != null) {
                    synchronized(closingDiscards) { closingDiscards.remove(id) }
                }
            }
        }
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
        val autoCopy = settings.state.value.autoCopy
        val delivery = PendingDelivery(
            id = held.id,
            audioFile = file,
            autoCopy = autoCopy,
            field = null,
            take = take,
        )
        synchronized(pendingDeliveries) { pendingDeliveries[held.id] = delivery }
        scope.launch {
            try {
                transcribeTake(
                    held.id,
                    autoCopy = autoCopy,
                    streamed = null,
                    deviceUid = held.deviceUid,
                    delivery = delivery,
                )
            } finally {
                val removed = synchronized(pendingDeliveries) { pendingDeliveries.remove(held.id) }
                if (removed?.state == DeliveryState.DELETED_ALL) store.deleteLater(file)
            }
        }
    }

    private fun finalizePendingDiscard() {
        discardJob?.cancel()
        discardJob = null
        pendingDiscard?.file?.delete()
        pendingDiscard = null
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
        importExternalAudio(asVoiceNoteSheet) { out -> AudioDecoder.decodeToWav16k(context, uri, out) }
    }

    internal fun importExternalAudio(
        asVoiceNoteSheet: Boolean,
        decode: suspend (File) -> Double,
    ) {
        if (!engine.isReady) {
            showNotice(Notice.Message(text(R.string.notice_model_needed_for_files)), 2800L)
            return
        }
        val id = UUID.randomUUID().toString()
        // What may not be kept is shown in its sheet, and goes when the sheet is closed.
        val temporary = settings.state.value.keepDictations == KeepDictations.NEVER
        // Decode under a temporary name so a crash or Delete all mid-decode leaves no recoverable WAV.
        val tempWav = store.newTemporaryAudioFile("decode-$id")
        val placeholder = Take(
            id = id,
            createdAtMs = System.currentTimeMillis(),
            durationSec = 0.0,
            audioFileName = null,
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
                val duration = decode(tempWav)
                if (!store.publishAudio(id, tempWav, duration)) {
                    // Closed or deleted while the file was still being read.
                    return@launch
                }
                transcribeTake(id, autoCopy = false)
            } catch (t: Throwable) {
                tempWav.delete()
                if (store.takeOrRemoved(id) == null) return@launch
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

    /** Writes a take once more, the way it was written first. The words it has stay when none are heard now. */
    fun rewriteTake(id: String) {
        val before = store.take(id)?.takeIf { it.state != TakeState.WRITING } ?: return
        store.update(id) { it.copy(state = TakeState.WRITING, failure = null) }
        scope.launch { transcribeTake(id, autoCopy = false, before = before) }
    }

    /** Writing [id] gave no words. Those it had [before] stay, and [notice] says that there are no new ones. */
    private fun endWithoutWords(id: String, before: Take?, notice: Notice, end: (Take) -> Take) {
        if (before?.hasWords != true) return store.update(id, end)
        store.update(id) { it.copy(state = TakeState.WRITTEN, failure = null) }
        if (store.take(id) != null) showNotice(notice, 3200L)
    }

    fun copyTake(take: Take) {
        if (!take.hasWords) return
        copyToClipboard(take.text)
        if (waitingResultId == take.id) {
            waitingResultId = null
            if (_ui.value.stageResult?.id == take.id) {
                _ui.value = _ui.value.copy(stageResult = null)
            }
            showNotice(Notice.Copied, 1600L)
            return
        }
        if (take.unseen) store.update(take.id) { it.copy(unseen = false) }
        _ui.value = _ui.value.copy(lastCopiedTakeId = take.id)
        showNotice(Notice.Copied, 1600L)
    }

    fun copyText(text: String) {
        if (text.isBlank()) return
        copyToClipboard(text)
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

    private suspend fun retryBlank(
        sound: LongSound, gain: Float, fromMicrophone: Boolean,
        previous: String, from: Int, cut: Int, end: Int,
    ): RecognizeResult? {
        val heard = recoverPiece(
            previous, from, cut, end,
            read = { a, b -> sound.read(a, b).also { NativeBridge.raise(it, gain) } },
            hasSpeech = engine::hasSpeechAfter,
        ) { samples ->
            val work = EngineWork(cutBefore = samples.size < end, cutAfter = end < sound.samples)
            engine.recognize(samples, owner = work, fromMicrophone = fromMicrophone)
        }
        if (heard != null && heard.status != "ok") throw MissingSpeech(failureOf(heard.status))
        return heard
    }

    /** Recognizes [sound] from [from] on, and answers whether all of it was heard with the known voice in mind. */
    private suspend fun recognizeFrom(
        id: String,
        sound: LongSound,
        from: Int,
        allText: StringBuilder,
        allWords: MutableList<NativeTimedWord>,
        fromMicrophone: Boolean,
        deviceUid: String?,
        gain: Float,
        previous: Pair<Int, String>? = null,
    ): Boolean {
        var before = previous
        val follows = fromMicrophone && settings.state.value.voiceLockEnabled && engine.hasSpeakerCond
        var allConditioned = true
        var anyChunk = false
        sound.pieces(from, follow = if (follows) { stretch -> speakerConditioning(stretch, deviceUid) } else null) { piece ->
            NativeBridge.raise(piece.samples, gain)
            val work = EngineWork(cutBefore = piece.from > 0, cutAfter = piece.to < sound.samples)
            var res = engine.recognize(
                piece.samples, piece.voice, piece.voiceOverTime, owner = work, fromMicrophone = fromMicrophone,
            )
            val last = before
            if (last != null && res.status == "ok" && res.text.isBlank() && !res.usedSpeakerConditioning && !follows) {
                res = retryBlank(sound, gain, fromMicrophone, last.second, last.first, piece.from, piece.to) ?: res
            }
            before = if (res.usedSpeakerConditioning) null else piece.from to res.text
            if (res.status != "ok") {
                throw RecognitionStopped(failureOf(res.status))
            }
            anyChunk = true
            allConditioned = allConditioned && res.usedSpeakerConditioning
            val offsetMs = (piece.from.toLong() * 1000L) / WavFile.SAMPLE_RATE.toLong()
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
            if (!piece.isAll) {
                setProgress(id, piece.to.toFloat() / sound.samples.toFloat())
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

    /** The words Voice Lock leaves of a recording. */
    private suspend fun followVoice(
        raw: String,
        words: List<NativeTimedWord>,
        sound: LongSound,
        conditioned: Boolean,
        deviceUid: String?,
    ): FollowedVoice {
        if (!settings.state.value.voiceLockEnabled || (conditioned && !requiresMatch)) return FollowedVoice(raw, words)
        return sound.follow(raw, words) { part, partWords, samples -> followVoiceIn(part, partWords, samples, deviceUid) }
    }

    /** The same for one stretch of it: [samples] are its sound, and the times of [words] count from its beginning. */
    private suspend fun followVoiceIn(
        raw: String,
        words: List<NativeTimedWord>,
        samples: FloatArray,
        deviceUid: String?,
    ): FollowedVoice {
        val timed = words.map { word ->
            VoiceLockTimedWord(
                startSeconds = word.t0Ms.coerceAtLeast(0L) / 1000.0,
                endSeconds = word.t1Ms.coerceAtLeast(word.t0Ms).coerceAtLeast(0L) / 1000.0,
            )
        }
        val result = withContext(Dispatchers.Default) {
            voiceLock.filterWordsAndMaybeEnroll(
                enabled = true,
                samples16k = samples,
                words = timed,
                activeDeviceUID = deviceUid,
            )
        }
        return FollowedVoice.of(raw, words, result, requiresMatch)
    }

    /** Delivers accepted words of a take cleared by "Delete all" once, keeping nothing. */
    private fun deliverCleared(delivery: PendingDelivery, take: Take, polished: String, suppressedAll: Boolean) {
        if (suppressedAll) return
        val field = delivery.field
        if (field != null) {
            if (field.write(polished)) return
            stageWaitingWords(delivery.id, take, polished)
            showNotice(Notice.Message(text(R.string.notice_words_in_ramble)), 3200L)
            return
        }
        if (delivery.autoCopy) {
            copyToClipboard(polished)
            showNotice(Notice.Copied, 1800L)
            return
        }
        stageWaitingWords(delivery.id, take, polished)
    }

    /** Holds accepted words in memory only until the person takes them once. */
    private fun stageWaitingWords(id: String, take: Take, polished: String) {
        waitingResultId = id
        _ui.value = _ui.value.copy(
            stageResult = Take(
                id = id,
                createdAtMs = take.createdAtMs,
                durationSec = take.durationSec,
                text = polished,
                state = TakeState.WRITTEN,
            ),
        )
    }

    private suspend fun transcribeTake(
        id: String,
        autoCopy: Boolean,
        streamed: StreamedResult? = null,
        deviceUid: String? = null,
        continuationTargetTakeId: String? = null,
        targetPackage: String? = null,
        /** The page does not show the words, so they stay in the list until someone has them. */
        waits: Boolean = false,
        /** The take as it was, when it is written once more from its page or from the list. */
        before: Take? = null,
        /** Owns delivery of a stopped microphone take from the closed microphone to its end. */
        delivery: PendingDelivery? = null,
    ) {
        fun failed(failure: TakeFailure) {
            val state = stateOf(delivery)
            if (state == DeliveryState.DELETED_ALL) return
            endWithoutWords(id, before, Notice.Error(text(Wording.failure(failure)))) {
                it.copy(state = TakeState.FAILED, failure = failure)
            }
            if (state == DeliveryState.ALIVE && delivery?.field != null && store.take(id) != null) {
                showNotice(Notice.Error(text(R.string.failure_not_written)), 3200L)
            }
        }
        fun nothingHeard() {
            val state = stateOf(delivery)
            if (state == DeliveryState.DELETED_ALL) return
            endWithoutWords(id, before, Notice.Message(text(R.string.take_nothing_heard))) {
                it.copy(state = TakeState.SILENT, text = "", words = emptyList(), unseen = false)
            }
            if (state == DeliveryState.ALIVE && delivery?.field != null && store.take(id) != null && _ui.value.notice == null) {
                showNotice(Notice.Message(text(R.string.take_nothing_heard)), 2400L)
            }
        }
        val take = store.takeOrRemoved(id)
            ?: delivery?.take?.takeIf { stateOf(delivery) == DeliveryState.DELETED_ALL }
            ?: return
        val fromMicrophone = take.isRecorded
        val file = store.audioFileFor(take)
            ?: delivery?.audioFile?.takeIf { stateOf(delivery) == DeliveryState.DELETED_ALL }
        if (file == null || !file.exists()) {
            failed(TakeFailure.RECORDING_MISSING)
            return
        }

        beingWritten++
        _ui.value = _ui.value.copy(isTranscribing = true)
        opening?.join()
        var reading: LongSound? = null
        val pauses = streamed?.pauses
            ?: if (fromMicrophone) runCatching { NativeThinkingPauses() }.getOrNull() else null
        try {
            val sound = withContext(Dispatchers.IO) { WavFile.Reader.open(file) }?.let(::LongSound)
            if (sound == null || sound.samples == 0) {
                sound?.close()
                nothingHeard()
                return
            }
            reading = sound

            val allText = StringBuilder()
            var allWords = mutableListOf<NativeTimedWord>()
            // The phrases whose words are as they were heard while the recording went on.
            var phrasesKept = 0
            val gain = if (fromMicrophone) sound.quietGain() else 1f

            var usedStreamed = false
            var usedSpeakerConditioning = false
            // What was recognized until the last pause is all of it, when nobody spoke after that.
            val phrases = streamed?.takeUnless { it.failed }?.let { listOfNotNull(it.withEarly, it) }.orEmpty()
                .filter { it.texts.isNotEmpty() }
            val all = phrases.firstOrNull { sound.isQuietFrom(it.samples, engine::isQuietAfter) }
            val parts = all ?: streamed?.takeIf { it in phrases }
            if (parts != null) {
                val (kept, tailStart) = if (all != null) {
                    all.texts.size to sound.samples
                } else {
                    NativeBridge.tailStart(
                        sound.samples,
                        parts.sampleCounts.toIntArray(),
                        StreamedResult.SHORTEST_ENDING,
                    )
                }
                if (tailStart <= sound.samples) {
                    val tailOk = runCatching {
                        usedSpeakerConditioning = parts.appendTo(
                            sound.samples, kept, tailStart, allText, allWords,
                            retry = { text, start, cut, end ->
                                retryBlank(sound, gain, fromMicrophone, text, start, cut, end)
                            },
                        ) {
                            val previous = if (kept > 0 && parts.conditioned.getOrNull(kept - 1) == false) {
                                (tailStart - parts.sampleCounts[kept - 1]) to parts.texts[kept - 1]
                            } else null
                            recognizeFrom(id, sound, tailStart, allText, allWords, fromMicrophone, deviceUid, gain, previous)
                        }
                    }.onFailure {
                        currentCoroutineContext().ensureActive()
                        // A failed recovery must not start over with the same pieces.
                        if (it is MissingSpeech) throw it
                    }.isSuccess
                    if (tailOk) {
                        usedStreamed = true
                        phrasesKept = if (all != null) streamed?.texts?.size ?: 0 else kept
                    } else {
                        allText.clear()
                        allWords.clear()
                    }
                }
            }

            if (!usedStreamed) {
                usedSpeakerConditioning =
                    recognizeFrom(id, sound, 0, allText, allWords, fromMicrophone, deviceUid, gain)
            }

            var raw = allText.toString().trim()
            if (raw.isEmpty()) {
                nothingHeard()
                return
            }
            if (pauses != null) {
                runCatching {
                    settlePauses(
                        pauses, raw, allWords, sound, deviceUid = deviceUid,
                        from = streamed?.sampleCounts.orEmpty().take(phrasesKept).sum(),
                        firstWord = streamed?.words.orEmpty().take(phrasesKept).sumOf { it.size },
                    )
                }.onSuccess { (text, words) ->
                    raw = text
                    allWords = words.toMutableList()
                }
            }

            val voice = if (fromMicrophone && (requiresMatch || stateOf(delivery) == DeliveryState.ALIVE)) {
                followVoice(raw, allWords, sound, usedSpeakerConditioning, deviceUid)
            } else {
                FollowedVoice(raw, allWords)
            }
            val effectiveWords = voice.words
            val suppressedAll = voice.suppressedAll
            if (suppressedAll && before?.hasWords == true) {
                endWithoutWords(id, before, Notice.Message(text(R.string.notice_voice_lock_ignored))) { it }
                return
            }
            val never = settings.state.value.keepDictations == KeepDictations.NEVER
            // Nobody looks at the page, it covers the words, or the next dictation has their place.
            val isHidden = never &&
                (!isOnScreen || settings.state.value.coverHistoryText || _ui.value.isRecording || beingWritten > 1)
            // Another voice is nobody's loss.
            val staysUnseen = (waits || isHidden && !autoCopy) && !suppressedAll
            val partialFiltered = voice.partial

            val (polished, wordCount) = withContext(Dispatchers.Default) {
                val text = runTextPipeline(
                    voice.text,
                    effectiveWords,
                    targetPackage = targetPackage,
                )
                text to RambleStats.countWords(text)
            }
            if (polished.isBlank()) {
                nothingHeard()
                return
            }

            val timedWords = effectiveWords.map {
                TimedWord(text = it.text, startSec = it.t0Ms / 1000.0, endSec = it.t1Ms / 1000.0)
            }
            fun saveWords() {
                store.update(id) {
                    it.copy(
                        text = polished,
                        rawVerbatimText = polished,
                        words = timedWords,
                        state = TakeState.WRITTEN,
                        failure = null,
                        voiceLockSuppressed = suppressedAll,
                        voiceLockPartialFiltered = partialFiltered && !suppressedAll,
                        unseen = when {
                            before != null -> it.unseen || staysUnseen
                            fromMicrophone -> staysUnseen
                            else -> it.unseen
                        },
                    )
                }
            }

            when (stateOf(delivery)) {
                DeliveryState.DELETED_ALL -> {
                    delivery?.let { deliverCleared(it, take, polished, suppressedAll) }
                    return
                }
                DeliveryState.DELETED_ALONE -> {
                    saveWords()
                    return
                }
                DeliveryState.ALIVE -> Unit
            }

            // A continued dictation: the words and the sound of the new part join the target take.
            // If they cannot be joined, or the part was deleted meanwhile, it goes on below as a take of its own.
            val merged = if (continuationTargetTakeId != null && !suppressedAll && store.take(id) != null) {
                joining.withLock {
                    withContext(Dispatchers.IO) {
                        if (stateOf(delivery) != DeliveryState.ALIVE) {
                            null
                        } else {
                            store.audioFileFor(take)?.let { audio ->
                                Continuation.append(
                                    store = store,
                                    takeId = continuationTargetTakeId,
                                    segmentText = polished,
                                    segmentWords = timedWords,
                                    segmentDurationSec = take.durationSec,
                                    segmentFlags = take.flags,
                                    segmentAudio = audio,
                                    segmentTakeId = id,
                                )
                            }
                        }
                    }
                }
            } else {
                null
            }

            // Recheck after the merge so Delete all delivers only the addition and single delete stops delivery.
            when (stateOf(delivery)) {
                DeliveryState.DELETED_ALL -> {
                    delivery?.let { deliverCleared(it, take, polished, suppressedAll) }
                    return
                }
                DeliveryState.DELETED_ALONE -> {
                    saveWords()
                    return
                }
                DeliveryState.ALIVE -> Unit
            }

            if (merged != null) {
                val liveMerged = store.take(merged.id) ?: return
                // Only the new part is copied.
                if (staysUnseen || isHidden) {
                    store.update(liveMerged.id) { it.copy(unseen = true) }
                } else {
                    waitingResultId = null
                    _ui.value = _ui.value.copy(stageResult = liveMerged, lastCopiedTakeId = null)
                    if (never) store.delete(liveMerged.id)
                }
                count(wordCount, take.durationSec)
                if (autoCopy) {
                    copyToClipboard(polished)
                    showNotice(Notice.Copied, 1800L)
                } else {
                    showKeptBadge(liveMerged.id)
                }
                return
            }

            saveWords()

            // Deleted meanwhile: its words wait with it for Undo, and go nowhere else.
            val finishedTake = store.take(id) ?: return
            // A take written again was counted the first time.
            if (!suppressedAll && take.text.isBlank()) {
                count(wordCount, finishedTake.durationSec)
            }
            if (fromMicrophone && before == null && !staysUnseen) {
                waitingResultId = null
                _ui.value = _ui.value.copy(stageResult = finishedTake)
                // The page a file was opened on, or a take was tried again on, removes it when it is closed.
                // Voice Lock can be wrong: what it left out stays until the app is closed.
                if (never && !suppressedAll) store.delete(id)
            }
            settings.state.value.keepDictations.maxAgeMs?.takeIf { !never }?.let { store.pruneOlderThan(it) }

            if (suppressedAll) {
                showNotice(Notice.Message(text(R.string.notice_voice_lock_ignored)), 2600L)
                return
            }

            val field = delivery?.field
            if (field != null) {
                if (field.write(polished)) {
                    handedOver(id)
                } else {
                    showNotice(Notice.Message(text(R.string.notice_words_in_ramble)), 3200L)
                }
                return
            }

            if (autoCopy) {
                copyToClipboard(polished)
                if (_ui.value.stageResult?.id == id) _ui.value = _ui.value.copy(lastCopiedTakeId = id)
                showNotice(Notice.Copied, 1800L)
            } else {
                showKeptBadge(id)
            }
        } catch (t: Throwable) {
            failed((t as? RecognitionStopped)?.failure ?: TakeFailure.NOT_WRITTEN)
        } finally {
            pauses?.close()
            reading?.close()
            clearProgressAndDraft(id)
            endWriting()
        }
    }

    /** The numbers are written to the disk, which the thread that draws does not wait for. */
    private fun count(words: Long, seconds: Double) {
        scope.launch(Dispatchers.IO) { statsStore.recordTake(words = words, speakingSeconds = seconds) }
    }

    /** The engine reports how a recognition ended as a status code: "ok", "aborted" or "error". */
    private fun failureOf(status: String): TakeFailure =
        if (status == "aborted") TakeFailure.INTERRUPTED else TakeFailure.NOT_WRITTEN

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
        wordBook.load()
        val effectiveStyle = resolveEffectiveToneStyle(toneStyle, targetPackage)
        // Literal mode bypasses all text cleanup, filler stripping, spoken
        // corrections, dictionary rewrites, and formatting before the pipeline runs.
        if (effectiveStyle == ToneStyle.LITERAL) {
            return raw
        }
        val cfg = PipelineConfigInput(
            replacements = ownReplacements(),
            snippets = ownSnippets(),
            words = words,
            includeStarter = true,
            proseMode = effectiveStyle != ToneStyle.CODE_TERMINAL,
            spokenCorrections = true,
            allowPressReturn = false,
            toneProfile = if (effectiveStyle == ToneStyle.AUTO) null else effectiveStyle.key,
            ownNames = ownNames.known,
        )
        return nativeRunner(raw, cfg)
    }

    private val ownNames = OwnNames(NativeBridge::ownNames)

    /** Searches the kept dictations for the person's names, now and after every change, beside whatever else runs. */
    suspend fun followOwnNames() {
        withContext(Dispatchers.Default) {
            store.takes.collect {
                val previous = ownNames.known
                ownNames.search(it)
                if (ownNames.known != previous) syncVocabulary()
            }
        }
    }

    private fun startMetering() {
        meteringJob?.cancel()
        meteringJob = scope.launch {
            while (isActive && recorder.isRecording) {
                val away = MicrophoneBreak.of(recorder.awayMs, recorder.durationSeconds)
                if (away == MicrophoneBreak.OVER) return@launch finish(CaptureEnd.MICROPHONE_STOPPED)
                if (_ui.value.paused != (away == MicrophoneBreak.WAITS)) waitForMicrophone(!_ui.value.paused)
                _sound.value = SoundNow(recorder.durationSeconds, recorder.level(), isOpen = !_ui.value.paused)
                delay(if (isOnScreen || keyboardField != null) LOOK_MS else LOOK_UNSEEN_MS)
            }
            recorder.brokenOff?.let(::finish)
        }
    }

    /** Somebody else has the microphone for a while, or it is back. The recording itself stays open. */
    private fun waitForMicrophone(waits: Boolean) {
        _ui.value = _ui.value.copy(paused = waits)
        if (waits) {
            livePreviewJob?.cancel()
            livePreviewJob = null
        } else {
            startLivePreview()
        }
        if (keyboardField == null) RecordingService.show(paused = waits)
    }

    /** A call took the microphone, it was unplugged, or the phone is full: what was heard until then is written. */
    private fun showBrokenOff(end: CaptureEnd, otherwise: Int) =
        showNotice(Notice.Error(text(if (end == CaptureEnd.NO_SPACE) R.string.failure_no_space else otherwise)), 5_000L)

    /** One piece of writing is over, with words or without. */
    private fun endWriting() {
        beingWritten--
        _ui.value = _ui.value.copy(isTranscribing = beingWritten > 0)
    }

    /** Called from the threads that recognize. The state may have moved on, so only the words are changed. */
    private fun showLiveDraft(id: String, raw: String, words: List<NativeTimedWord>) {
        if (activeTakeId != id) return
        val draft = runCatching { runTextPipeline(raw, words) }.getOrDefault(raw.trim())
        if (draft.isBlank() || requiresMatch) return
        draftIsLate = false
        // A recording that has ended meanwhile does not write into the next one.
        _ui.update { if (it.isRecording && recorder.isRecording && activeTakeId == id) it.copy(liveDraft = draft) else it }
    }

    private fun startLivePreview() {
        scope.launch {
            opening?.join()
            engine.wake()
        }
        livePreviewJob?.cancel()
        if (requiresMatch) return
        val id = activeTakeId ?: return
        val stream = liveStream
        draftIsLate = false
        livePreviewJob = scope.launch(Dispatchers.Default) {
            opening?.join()
            delay(1_800L)
            while (isActive && recorder.isRecording) {
                // At a pause the words come from the stream, and nothing new is heard until somebody speaks.
                val snap = if (stream?.isAhead == true) FloatArray(0) else recorder.recentSamples(maxSeconds = 18)
                if (snap.size >= WavFile.SAMPLE_RATE) {
                    NativeBridge.raise(snap, NativeBridge.quietGain(snap))
                    val res = engine.recognize(snap, owner = previewWork, marks = false)
                    if (res.status == "ok") showLiveDraft(id, res.text, res.words) else draftIsLate = true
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
        if (deliveryState(id) != DeliveryState.ALIVE || store.take(id) == null) return
        val next = _ui.value.progressByTakeId.toMutableMap()
        next[id] = value.coerceIn(0f, 1f)
        _ui.value = _ui.value.copy(progressByTakeId = next)
    }

    private fun setDraft(id: String, text: String) {
        if (requiresMatch || deliveryState(id) != DeliveryState.ALIVE || store.take(id) == null) return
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

    init {
        scope.launch {
            combine(store.unsaved, wordBook.unsaved) { takes, words -> takes || words }.collect { full ->
                if (full) showNotice(Notice.Error(text(R.string.failure_no_space)), 5_000L)
            }
        }
    }

    private companion object {
        const val UNDO_MS = 5_000

        /** As on the Mac: a wrong full stop is a smaller harm than a wait. */
        const val PAUSE_PATIENCE_MS = 400L

        /** So much of the end of a recording is looked through for pauses at most. */
        const val LONGEST_END = 60 * WavFile.SAMPLE_RATE

        /** How often the microphone is asked how loud it is, and whether it is still there. */
        const val LOOK_MS = 50L
        const val LOOK_UNSEEN_MS = 250L
        const val TAUGHT = "openramble-teach-"
        val COPIES = listOf(TAUGHT, AudioDecoder.COPY)
    }
}
