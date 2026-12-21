package com.waiwai.openramble.model

import com.waiwai.openramble.system.WavFile
import kotlinx.serialization.Serializable
import java.io.File
import java.util.UUID
import kotlin.math.roundToLong

enum class PauseState {
    IDLE,
    RECORDING,
    PAUSED,
    FINISHED,
    ABORTED,
}

@Serializable
data class PauseInterval(
    val pausedAtMs: Long,
    val resumedAtMs: Long? = null,
)

enum class DraftRecoveryReason {
    USER_CANCELLED,
    UNEXPECTED_EXIT,
    MANUAL_CHECKPOINT,
}

@Serializable
data class RecoverableDraft(
    val rambleId: String,
    val activeElapsedMs: Long,
    val pausedElapsedMs: Long,
    val pauseCount: Int,
    val partialTranscript: String,
    val lastCheckpointAtMs: Long,
    val reason: DraftRecoveryReason,
)

/**
 * Pure elapsed-duration and pause-interval tracker mirroring `core/ramble-core/src/pause.rs`.
 * Supports arbitrary pause/resume cycles while excluding paused intervals from speaking duration.
 */
class PauseTracker(val rambleId: String) {
    private var state: PauseState = PauseState.IDLE
    private var startedAtMs: Long? = null
    private var endedAtMs: Long? = null
    private var segmentStartedAtMs: Long = 0L
    private var pausedAtMs: Long = 0L
    private var activeElapsedMs: Long = 0L
    private var pausedElapsedMs: Long = 0L
    private val intervals = mutableListOf<PauseInterval>()
    private var partialTranscript: String = ""
    private var draft: RecoverableDraft? = null

    val currentState: PauseState get() = state
    val isRecording: Boolean get() = state == PauseState.RECORDING
    val isPaused: Boolean get() = state == PauseState.PAUSED
    val isActive: Boolean get() = isRecording || isPaused
    val pauseCount: Int get() = intervals.size
    val pauseIntervals: List<PauseInterval> get() = intervals.toList()
    val recoverableDraft: RecoverableDraft? get() = draft

    fun start(atMs: Long) {
        startedAtMs = atMs
        endedAtMs = null
        activeElapsedMs = 0L
        pausedElapsedMs = 0L
        intervals.clear()
        draft = null
        segmentStartedAtMs = atMs
        state = PauseState.RECORDING
    }

    fun pause(atMs: Long): Boolean {
        if (state != PauseState.RECORDING) return false
        activeElapsedMs += (atMs - segmentStartedAtMs).coerceAtLeast(0L)
        pausedAtMs = atMs
        intervals.add(PauseInterval(pausedAtMs = atMs, resumedAtMs = null))
        state = PauseState.PAUSED
        return true
    }

    fun resume(atMs: Long): Boolean {
        if (state != PauseState.PAUSED) return false
        pausedElapsedMs += (atMs - pausedAtMs).coerceAtLeast(0L)
        val lastIdx = intervals.lastIndex
        if (lastIdx >= 0 && intervals[lastIdx].resumedAtMs == null) {
            intervals[lastIdx] = intervals[lastIdx].copy(resumedAtMs = atMs)
        }
        segmentStartedAtMs = atMs
        state = PauseState.RECORDING
        return true
    }

    fun activeElapsedMs(atMs: Long): Long = when (state) {
        PauseState.RECORDING -> activeElapsedMs + (atMs - segmentStartedAtMs).coerceAtLeast(0L)
        else -> activeElapsedMs
    }

    fun pausedElapsedMs(atMs: Long): Long = when (state) {
        PauseState.PAUSED -> pausedElapsedMs + (atMs - pausedAtMs).coerceAtLeast(0L)
        else -> pausedElapsedMs
    }

    fun checkpoint(transcript: String, atMs: Long): RecoverableDraft {
        partialTranscript = transcript
        val snap = RecoverableDraft(
            rambleId = rambleId,
            activeElapsedMs = activeElapsedMs(atMs),
            pausedElapsedMs = pausedElapsedMs(atMs),
            pauseCount = pauseCount,
            partialTranscript = partialTranscript,
            lastCheckpointAtMs = atMs,
            reason = DraftRecoveryReason.MANUAL_CHECKPOINT,
        )
        draft = snap
        return snap
    }

    fun finish(atMs: Long): Long {
        settleAt(atMs)
        state = PauseState.FINISHED
        return activeElapsedMs
    }

    fun abort(reason: DraftRecoveryReason, atMs: Long): RecoverableDraft {
        settleAt(atMs)
        state = PauseState.ABORTED
        val snap = RecoverableDraft(
            rambleId = rambleId,
            activeElapsedMs = activeElapsedMs,
            pausedElapsedMs = pausedElapsedMs,
            pauseCount = pauseCount,
            partialTranscript = partialTranscript,
            lastCheckpointAtMs = atMs,
            reason = reason,
        )
        draft = snap
        return snap
    }

    private fun settleAt(atMs: Long) {
        when (state) {
            PauseState.RECORDING -> activeElapsedMs += (atMs - segmentStartedAtMs).coerceAtLeast(0L)
            PauseState.PAUSED -> {
                pausedElapsedMs += (atMs - pausedAtMs).coerceAtLeast(0L)
                val lastIdx = intervals.lastIndex
                if (lastIdx >= 0 && intervals[lastIdx].resumedAtMs == null) {
                    intervals[lastIdx] = intervals[lastIdx].copy(resumedAtMs = atMs)
                }
            }
            else -> Unit
        }
        endedAtMs = atMs
    }
}

enum class RollingError {
    WINDOW_EXPIRED,
    DUPLICATE_SEGMENT,
    NON_MONOTONIC_TIMESTAMP,
}

@Serializable
data class RollingSegment(
    val segmentId: String,
    val recordedAtMs: Long,
    val durationSec: Double,
    val text: String,
    val audioFileName: String? = null,
    val flags: List<MomentFlag> = emptyList(),
)

/**
 * Immutable segment group under one Ramble ID mirroring `core/ramble-history/src/rolling.rs`.
 */
class RollingRamble private constructor(
    val rambleId: String,
    val createdAtMs: Long,
    private var _lastUpdatedAtMs: Long,
    private val _segments: MutableList<RollingSegment>,
) {
    val lastUpdatedAtMs: Long get() = _lastUpdatedAtMs
    val segments: List<RollingSegment> get() = _segments.toList()

    fun canContinue(nowMs: Long, windowMs: Long = DEFAULT_CONTINUATION_WINDOW_MS): Boolean {
        if (windowMs < 0L) return false
        val delta = nowMs - _lastUpdatedAtMs
        return delta in 0L..windowMs
    }

    /** Appends an immutable segment or returns the [RollingError] explaining rejection. */
    fun appendSegment(
        segment: RollingSegment,
        windowMs: Long = DEFAULT_CONTINUATION_WINDOW_MS,
    ): RollingError? {
        if (_segments.any { it.segmentId == segment.segmentId }) {
            return RollingError.DUPLICATE_SEGMENT
        }
        if (segment.recordedAtMs < _lastUpdatedAtMs) {
            return RollingError.NON_MONOTONIC_TIMESTAMP
        }
        if (!canContinue(segment.recordedAtMs, windowMs)) {
            return RollingError.WINDOW_EXPIRED
        }
        _lastUpdatedAtMs = segment.recordedAtMs
        _segments.add(segment)
        return null
    }

    fun mergedTranscript(): String =
        _segments.map { it.text.trim() }.filter { it.isNotEmpty() }.joinToString("\n\n")

    fun totalDurationSec(): Double =
        _segments.sumOf { if (it.durationSec.isFinite() && it.durationSec > 0.0) it.durationSec else 0.0 }

    fun mergedFlags(): List<MomentFlag> {
        val combined = mutableListOf<MomentFlag>()
        var baseMs = 0L
        for (seg in _segments) {
            for (flag in seg.flags) {
                combined.add(flag.copy(offsetMs = baseMs + flag.offsetMs.coerceAtLeast(0L)))
            }
            val segMs = if (seg.durationSec.isFinite() && seg.durationSec > 0.0) {
                (seg.durationSec * 1_000.0).roundToLong()
            } else {
                0L
            }
            baseMs += segMs
        }
        return MomentFlags.sorted(combined)
    }

    companion object {
        /** Default 45-minute continuation window (2,700,000 ms). */
        const val DEFAULT_CONTINUATION_WINDOW_MS: Long = 45L * 60L * 1_000L

        fun start(rambleId: String, first: RollingSegment): RollingRamble =
            RollingRamble(
                rambleId = rambleId,
                createdAtMs = first.recordedAtMs,
                _lastUpdatedAtMs = first.recordedAtMs,
                _segments = mutableListOf(first),
            )
    }
}

/**
 * Coordinates 45-minute Rolling Ramble continuation directly against [TakeStore].
 */
object RollingRambleManager {
    fun canAutoContinue(take: Take, nowMs: Long = System.currentTimeMillis()): Boolean {
        if (take.state != TakeState.WRITTEN || take.voiceLockSuppressed) return false
        val delta = nowMs - take.createdAtMs
        return delta in 0L..RollingRamble.DEFAULT_CONTINUATION_WINDOW_MS
    }

    /**
     * Appends a newly transcribed continuation segment onto an existing [Take],
     * rebasing word timestamps and moment flags onto the merged timeline while
     * preserving the Clean Verbatim layer.
     *
     * With [segmentAudio] the sound of the new part joins the take's own, so the whole take can be
     * played and recognized again. When it cannot be joined nothing changes and the result is
     * `null`: the new part then stays a take of its own.
     */
    fun appendSegmentToTake(
        store: TakeStore,
        takeId: String,
        segmentText: String,
        segmentWords: List<TimedWord>,
        segmentDurationSec: Double,
        segmentFlags: List<MomentFlag> = emptyList(),
        segmentAudio: File? = null,
    ): Take? {
        val existing = store.take(takeId) ?: return null
        val cleanSegment = segmentText.trim()
        if (cleanSegment.isEmpty()) return existing

        val before = store.audioFileFor(existing)
        var joined: File? = null
        val baseSec = if (segmentAudio == null) {
            existing.durationSec.coerceAtLeast(0.0)
        } else {
            if (before == null) return null
            val file = store.newAudioFile("$takeId-${UUID.randomUUID()}")
            joined = file
            runCatching { WavFile.join(before, segmentAudio, file) }.getOrElse {
                file.delete()
                return null
            }
        }
        val baseMs = (baseSec * 1_000.0).roundToLong()
        val rebasedWords = segmentWords.map { w ->
            w.copy(startSec = w.startSec + baseSec, endSec = w.endSec + baseSec)
        }
        val rebasedFlags = segmentFlags.map { f ->
            f.copy(offsetMs = baseMs + f.offsetMs.coerceAtLeast(0L))
        }

        val baseText = existing.cleanVerbatimText().trim()
        val mergedText = if (baseText.isEmpty()) cleanSegment else "$baseText\n\n$cleanSegment"
        val mergedFlags = MomentFlags.sorted(existing.flags + rebasedFlags)
        val groupId = existing.rambleGroupId ?: existing.id

        store.update(takeId) { current ->
            current.copy(
                rambleGroupId = groupId,
                segmentCount = current.segmentCount + 1,
                audioFileName = joined?.name ?: current.audioFileName,
                durationSec = baseSec + segmentDurationSec.coerceAtLeast(0.0),
                text = mergedText,
                rawVerbatimText = mergedText,
                words = current.words + rebasedWords,
                flags = mergedFlags,
                state = TakeState.WRITTEN,
                failure = null,
            )
        }
        if (joined != null) before?.delete()
        return store.take(takeId)
    }
}
