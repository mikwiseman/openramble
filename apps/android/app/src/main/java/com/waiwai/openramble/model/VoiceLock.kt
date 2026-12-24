package com.waiwai.openramble.model

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.time.Instant
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Locally learned on-device voiceprint for pause-only Voice Lock.
 *
 * Holds a single 256-float L2-normalized embedding (~1 KB) plus enrollment
 * progress and the microphone identifier it was learned on. Stored only in
 * app-private storage (`allowBackup="false"`), never synced, and removable in
 * one tap. Uses the exact JSON schema as macOS/iOS/desktop.
 */
@Serializable
data class VoiceLockProfile(
    val embedding: List<Float>,
    val enrolledSeconds: Double,
    val sampleCount: Int,
    @SerialName("enrolledDeviceUID")
    val enrolledDeviceUID: String? = null,
    val updatedAt: String = Instant.now().toString(),
) {
    val isReady: Boolean
        get() = isReady(VoiceLockGate.DEFAULT_REQUIRED_ENROLLED_SECONDS)

    fun isReady(requiredSeconds: Double): Boolean =
        enrolledSeconds.isFinite() &&
            enrolledSeconds >= requiredSeconds &&
            embedding.size == VoiceLockGate.EMBEDDING_DIMENSION &&
            embedding.all { it.isFinite() }
}

/**
 * Active-frame acoustic measurements used by Voice Lock's enrollment filter
 * and fail-open safety checks.
 */
data class VoiceLockAudioStats(
    val rmsDBFS: Double,
    val voicingRatio: Double,
    val spectralFlatness: Double,
    val voicedSeconds: Double,
) {
    /**
     * A good piece of a lesson counts from its beginning to its end, with the breaths in it, so
     * four lines are a whole voice. That knows a person as well as twice as much sound does: 13.0
     * wrong words of 100 in a cafe with a stranger beside them, with either (40 people of
     * LibriSpeech).
     *
     * It never counts for more than twice the voice in it. Whoever pauses for long would otherwise
     * be done with 3 seconds of voice, and with a voice known from so little, sentences of a long
     * dictation go missing.
     */
    fun readAloud(seconds: Double) =
        copy(voicedSeconds = maxOf(voicedSeconds, minOf(seconds, 2 * voicedSeconds)))
}

/**
 * Pure cross-platform policy deciding whether Voice Lock runs natively inside
 * a `TS-FastConformer` encoder or via post-hoc Viterbi word filtering.
 */
data class VoiceLockFilterMode(
    val useNativeConditioning: Boolean,
    val usePostFilter: Boolean,
) {
    companion object {
        fun resolve(hasSpeakerConditioning: Boolean, voiceLockEnabled: Boolean): VoiceLockFilterMode =
            VoiceLockFilterMode(
                useNativeConditioning = voiceLockEnabled && hasSpeakerConditioning,
                usePostFilter = voiceLockEnabled && !hasSpeakerConditioning,
            )
    }
}

/** Why Voice Lock kept a take. */
enum class VoiceLockKeepReason {
    PROFILE_NOT_READY,
    MICROPHONE_CHANGED,
    TOO_SHORT,
    TOO_QUIET,
    WHISPER_PROFILE,
    SIMILARITY_UNAVAILABLE,
    SPEAKER_MATCHED,
}

/** Pure gating verdict for one recognized dictation take. */
sealed interface VoiceLockDecision {
    val shouldKeep: Boolean

    data class Keep(val reason: VoiceLockKeepReason) : VoiceLockDecision {
        override val shouldKeep: Boolean = true
    }

    data class SuppressStranger(val score: Float) : VoiceLockDecision {
        override val shouldKeep: Boolean = false
    }
}

/** Whole-clip and best active 2.0 s sub-window cosine similarity. */
data class VoiceSimilarity(
    val whole: Float,
    val maxSubWindow: Float,
)

/** Single-pass dense speaker scan against an enrolled voiceprint (80 ms steps). */
class VoiceSpeakerScan(
    val wholeSimilarity: Float,
    val stepSimilarities: FloatArray,
)

/** Pure word timing interval (in seconds from take start) for Viterbi filtering. */
data class VoiceLockTimedWord(
    val startSeconds: Double,
    val endSeconds: Double,
)

/** Configuration for single-pass dense-curve 2-state Viterbi word filtering. */
data class VoiceLockWordFilterConfig(
    val stepSeconds: Double = DEFAULT_STEP_SECONDS,
    val tdtOnsetCapSeconds: Double = DEFAULT_TDT_ONSET_CAP_SECONDS,
    val loThreshold: Float = DEFAULT_LO_THRESHOLD,
    val loScale: Float = DEFAULT_LO_SCALE,
    val loMin: Float = DEFAULT_LO_MIN,
    val hiOwnerThreshold: Float = DEFAULT_HI_OWNER_THRESHOLD,
    val strangerValleyThreshold: Float = DEFAULT_STRANGER_VALLEY_THRESHOLD,
    val strangerValleyScale: Float = DEFAULT_STRANGER_VALLEY_SCALE,
    val strangerValleyMin: Float = DEFAULT_STRANGER_VALLEY_MIN,
    val separationMargin: Float = DEFAULT_SEPARATION_MARGIN,
    val wholeThreshold: Float = DEFAULT_WHOLE_THRESHOLD,
    val switchPenalty: Float = DEFAULT_SWITCH_PENALTY,
    val pauseGapSeconds: Double = DEFAULT_PAUSE_GAP_SECONDS,
    val tdtStretchedSpanSeconds: Double = DEFAULT_TDT_STRETCHED_SPAN_SECONDS,
    val pausePenaltyScale: Float = DEFAULT_PAUSE_PENALTY_SCALE,
    val minWordDurationSeconds: Double = DEFAULT_MIN_WORD_DURATION_SECONDS,
    val maxWordDurationSeconds: Double = DEFAULT_MAX_WORD_DURATION_SECONDS,
) {
    companion object {
        const val DEFAULT_STEP_SECONDS = 0.08
        const val DEFAULT_TDT_ONSET_CAP_SECONDS = 0.48
        const val DEFAULT_LO_THRESHOLD = 0.35f
        const val DEFAULT_LO_SCALE = 0.48f
        const val DEFAULT_LO_MIN = 0.22f
        const val DEFAULT_HI_OWNER_THRESHOLD = 0.50f
        const val DEFAULT_STRANGER_VALLEY_THRESHOLD = 0.30f
        const val DEFAULT_STRANGER_VALLEY_SCALE = 0.40f
        const val DEFAULT_STRANGER_VALLEY_MIN = 0.18f
        const val DEFAULT_SEPARATION_MARGIN = 0.40f
        const val DEFAULT_WHOLE_THRESHOLD = 0.25f
        const val DEFAULT_SWITCH_PENALTY = 0.40f
        const val DEFAULT_PAUSE_GAP_SECONDS = 0.30
        const val DEFAULT_TDT_STRETCHED_SPAN_SECONDS = 0.85
        const val DEFAULT_PAUSE_PENALTY_SCALE = 0.04f
        const val DEFAULT_MIN_WORD_DURATION_SECONDS = 0.15
        const val DEFAULT_MAX_WORD_DURATION_SECONDS = 0.50
    }
}

/** Outcome of pure per-word Voice Lock filtering. */
sealed interface VoiceLockWordFilterResult {
    data class PassThrough(val reason: VoiceLockKeepReason) : VoiceLockWordFilterResult
    data class SuppressAll(val score: Float) : VoiceLockWordFilterResult
    data class KeepSubset(val keptIndices: List<Int>) : VoiceLockWordFilterResult
}

/**
 * Pluggable local 256-dim speaker embedder (WeSpeaker ResNet34 interface).
 * Strictly offline; returning null always fails open cleanly.
 */
interface VoiceEmbedder {
    val isAvailable: Boolean

    fun embed(samples: FloatArray): FloatArray?

    fun scan(samples: FloatArray, voiceprint: FloatArray): VoiceSpeakerScan? = null

    fun buildFddt(samples: FloatArray, voiceprint: FloatArray): FloatArray? = null

    fun similarity(samples: FloatArray, voiceprint: FloatArray): VoiceSimilarity? {
        if (!isAvailable ||
            samples.size < VoiceLockGate.MINIMUM_VOICE_EMBEDDING_SAMPLES ||
            voiceprint.size != VoiceLockGate.EMBEDDING_DIMENSION
        ) {
            return null
        }
        val target = VoiceLockMath.l2Normalize(voiceprint) ?: return null
        val wholeRaw = embed(samples) ?: return null
        val wholeEmb = VoiceLockMath.l2Normalize(wholeRaw) ?: return null
        if (wholeEmb.size != VoiceLockGate.EMBEDDING_DIMENSION) return null

        val wholeSim = VoiceLockMath.cosineSimilarity(wholeEmb, target)
        var maxSub = wholeSim

        for (range in VoiceLockMath.activeSubWindowRanges(samples, VoiceLockGate.SAMPLE_RATE)) {
            val slice = samples.copyOfRange(range.first, range.last + 1)
            val subRaw = embed(slice) ?: continue
            val subEmb = VoiceLockMath.l2Normalize(subRaw) ?: continue
            if (subEmb.size == VoiceLockGate.EMBEDDING_DIMENSION) {
                val sim = VoiceLockMath.cosineSimilarity(subEmb, target)
                if (sim > maxSub) maxSub = sim
            }
        }
        return VoiceSimilarity(whole = wholeSim, maxSubWindow = maxSub)
    }
}

object VoiceLockMath {
    fun l2Normalize(vector: FloatArray): FloatArray? {
        if (vector.isEmpty()) return null
        var sumSq = 0.0f
        for (value in vector) {
            if (!value.isFinite()) return null
            sumSq += value * value
        }
        val norm = sqrt(sumSq)
        if (norm <= 1e-6f) return null
        val inv = 1.0f / norm
        return FloatArray(vector.size) { i -> vector[i] * inv }
    }

    fun cosineSimilarity(a: FloatArray, b: FloatArray): Float {
        if (a.size != b.size || a.isEmpty()) return 0f
        var dot = 0f
        var normA = 0f
        var normB = 0f
        for (i in a.indices) {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        val denom = sqrt(normA) * sqrt(normB)
        if (denom <= 1e-6f) return 0f
        return (dot / denom).coerceIn(-1f, 1f)
    }

    /**
     * Up to 5 evenly-spaced active 2.0 s sub-windows for clips longer than 2.6 s.
     * Matches macOS `CoreMLSpeakerDiarizer.activeSubWindowRanges`.
     */
    fun activeSubWindowRanges(samples: FloatArray, sampleRate: Int = VoiceLockGate.SAMPLE_RATE): List<IntRange> {
        if (sampleRate <= 0) return emptyList()
        val windowSamples = 2 * sampleRate
        val shortClipThreshold = (2.6 * sampleRate.toDouble()).toInt()
        if (samples.size <= shortClipThreshold || samples.size < windowSamples) return emptyList()

        val maxStart = samples.size - windowSamples
        val windowCount = (samples.size.toDouble() / (1.8 * sampleRate.toDouble())).toInt().coerceIn(2, 5)
        val ranges = ArrayList<IntRange>(windowCount)
        for (i in 0 until windowCount) {
            val start = if (windowCount == 1) {
                0
            } else {
                floor((i.toDouble() * maxStart.toDouble()) / (windowCount - 1).toDouble()).toInt()
            }
            val endExclusive = min(samples.size, start + windowSamples)
            if (sliceRms(samples, start, endExclusive) >= 0.002f) {
                ranges.add(start until endExclusive)
            }
        }
        return ranges
    }

    private fun sliceRms(samples: FloatArray, start: Int, endExclusive: Int): Float {
        val count = endExclusive - start
        if (count <= 0) return 0f
        var sumSq = 0f
        for (i in start until endExclusive) {
            val s = samples[i]
            sumSq += s * s
        }
        return sqrt(sumSq / count.toFloat())
    }
}

/** Why an active teaching sample was not added to a Voice Lock profile. */
enum class VoiceLockEnrollmentRejection {
    TOO_SHORT,
    TOO_QUIET,
    TOO_NOISY,
    ANOTHER_VOICE,
}

/**
 * How much sound of a lesson is judged at once. A piece with too little voice
 * in it, because the person took a breath between two lines, is not thrown
 * away: it is judged again together with the next second.
 */
class VoiceLockLessonPiece {
    /** Judged once this much sound is there. */
    var seconds = LINE
        private set

    /** Too little voice. Whether its sound stays for the next judgement. */
    fun isKeptWithTooLittleVoice(): Boolean {
        if (seconds + MORE > LONGEST) {
            beginAnew()
            return false
        }
        seconds += MORE
        return true
    }

    /** It was judged, or cleared. */
    fun beginAnew() {
        seconds = LINE
    }

    companion object {
        /** One line to read. */
        const val LINE = 3.5
        private const val MORE = 1.0

        /** Whoever says so little in so much time has stopped reading. */
        private const val LONGEST = 10.5
    }
}

/** Result of evaluating a single sample for active Voice Lock teaching. */
sealed interface VoiceLockEnrollResult {
    data class Accepted(val profile: VoiceLockProfile) : VoiceLockEnrollResult
    data class Rejected(val reason: VoiceLockEnrollmentRejection) : VoiceLockEnrollResult

    /** The phone could not keep it. What was kept before stays as it was. */
    data object NotSaved : VoiceLockEnrollResult
}

/** Pure, deterministic policy for auto-learned pause-only Voice Lock.
 *
 * Exact parity with macOS `VoiceLock.swift` and Rust `ramble_core::voice_lock`:
 * - Raw audio reaches ORE untouched (`+0.00 pp` speech regression).
 * - Silent auto-enrollment learns 12 s of clean solo speech on the active mic.
 * - Cosine threshold `theta = 0.20` gates stranger pause bleed while preserving
 *   amplitude-invariant quiet speech, whispered speech, short utterances,
 *   digital silence (`< -78 dBFS`), mic switches, and missing speaker runtimes.
 */
data class VoiceLockGate(
    val theta: Float = DEFAULT_THETA,
    val requiredEnrolledSeconds: Double = DEFAULT_REQUIRED_ENROLLED_SECONDS,
    val minVoicedSeconds: Double = DEFAULT_MIN_VOICED_SECONDS,
    val quietFloorDBFS: Double = DEFAULT_QUIET_FLOOR_DBFS,
    val whisperVoicingCeiling: Double = DEFAULT_WHISPER_VOICING_CEILING,
    val whisperFlatnessFloor: Double = DEFAULT_WHISPER_FLATNESS_FLOOR,
    val minEnrollmentVoicedSeconds: Double = DEFAULT_MIN_ENROLLMENT_VOICED_SECONDS,
    val minEnrollmentRMSDBFS: Double = DEFAULT_MIN_ENROLLMENT_RMS_DBFS,
    val maxEnrollmentSpectralFlatness: Double = DEFAULT_MAX_ENROLLMENT_SPECTRAL_FLATNESS,
    val minEnrollmentConsistency: Float = DEFAULT_MIN_ENROLLMENT_CONSISTENCY,
) {
    fun diagnoseEnrollmentCandidate(stats: VoiceLockAudioStats): VoiceLockEnrollmentRejection? {
        if (!stats.voicedSeconds.isFinite() || stats.voicedSeconds < minEnrollmentVoicedSeconds) {
            return VoiceLockEnrollmentRejection.TOO_SHORT
        }
        if (!stats.rmsDBFS.isFinite() || stats.rmsDBFS < minEnrollmentRMSDBFS) {
            return VoiceLockEnrollmentRejection.TOO_QUIET
        }
        val isWhisper = stats.voicingRatio.isFinite() &&
            stats.spectralFlatness.isFinite() &&
            stats.voicingRatio < whisperVoicingCeiling &&
            stats.spectralFlatness > whisperFlatnessFloor
        if (!stats.spectralFlatness.isFinite() ||
            stats.spectralFlatness > maxEnrollmentSpectralFlatness ||
            isWhisper
        ) {
            return VoiceLockEnrollmentRejection.TOO_NOISY
        }
        return null
    }

    fun isCleanEnrollmentCandidate(stats: VoiceLockAudioStats): Boolean =
        diagnoseEnrollmentCandidate(stats) == null

    fun enrollChecked(
        profile: VoiceLockProfile?,
        embedding: FloatArray,
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        nowIso8601: String = Instant.now().toString(),
    ): VoiceLockEnrollResult {
        val acousticIssue = diagnoseEnrollmentCandidate(stats)
        if (acousticIssue != null) {
            return VoiceLockEnrollResult.Rejected(acousticIssue)
        }
        if (embedding.size != EMBEDDING_DIMENSION) {
            return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_SHORT)
        }
        val normalized = VoiceLockMath.l2Normalize(embedding)
            ?: return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_QUIET)

        if (profile != null &&
            profile.embedding.size == EMBEDDING_DIMENSION &&
            profile.embedding.all { it.isFinite() } &&
            profile.enrolledDeviceUID == activeDeviceUID
        ) {
            if (profile.isReady(requiredEnrolledSeconds)) {
                return VoiceLockEnrollResult.Accepted(profile)
            }
            val consistency = VoiceLockMath.cosineSimilarity(profile.embedding.toFloatArray(), normalized)
            if (!consistency.isFinite() || consistency < minEnrollmentConsistency) {
                return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.ANOTHER_VOICE)
            }
            val prevWeight = max(0.1, profile.enrolledSeconds).toFloat()
            val newWeight = max(0.1, stats.voicedSeconds).toFloat()
            val totalWeight = prevWeight + newWeight
            val blended = FloatArray(EMBEDDING_DIMENSION) { i ->
                (profile.embedding[i] * prevWeight + normalized[i] * newWeight) / totalWeight
            }
            val updated = VoiceLockMath.l2Normalize(blended)
                ?: return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_QUIET)
            return VoiceLockEnrollResult.Accepted(
                VoiceLockProfile(
                    embedding = updated.toList(),
                    enrolledSeconds = profile.enrolledSeconds + stats.voicedSeconds,
                    sampleCount = profile.sampleCount + 1,
                    enrolledDeviceUID = activeDeviceUID,
                    updatedAt = nowIso8601,
                ),
            )
        }

        return VoiceLockEnrollResult.Accepted(
            VoiceLockProfile(
                embedding = normalized.toList(),
                enrolledSeconds = stats.voicedSeconds,
                sampleCount = 1,
                enrolledDeviceUID = activeDeviceUID,
                updatedAt = nowIso8601,
            ),
        )
    }

    fun enroll(
        profile: VoiceLockProfile?,
        embedding: FloatArray,
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        nowIso8601: String = Instant.now().toString(),
    ): VoiceLockProfile? = when (val res = enrollChecked(profile, embedding, stats, activeDeviceUID, nowIso8601)) {
        is VoiceLockEnrollResult.Accepted -> res.profile
        else -> null
    }

    fun precheckFailOpen(
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        profile: VoiceLockProfile?,
    ): VoiceLockKeepReason? {
        if (profile == null || !profile.isReady(requiredEnrolledSeconds)) {
            return VoiceLockKeepReason.PROFILE_NOT_READY
        }
        if (activeDeviceUID != profile.enrolledDeviceUID) {
            return VoiceLockKeepReason.MICROPHONE_CHANGED
        }
        if (!stats.voicedSeconds.isFinite() || stats.voicedSeconds < minVoicedSeconds) {
            return VoiceLockKeepReason.TOO_SHORT
        }
        if (!stats.rmsDBFS.isFinite() || stats.rmsDBFS < quietFloorDBFS) {
            return VoiceLockKeepReason.TOO_QUIET
        }
        if (stats.voicingRatio.isFinite() &&
            stats.spectralFlatness.isFinite() &&
            stats.voicingRatio < whisperVoicingCeiling &&
            stats.spectralFlatness > whisperFlatnessFloor
        ) {
            return VoiceLockKeepReason.WHISPER_PROFILE
        }
        return null
    }

    fun evaluate(
        stats: VoiceLockAudioStats,
        wholeSimilarity: Float?,
        maxSubWindowSimilarity: Float?,
        activeDeviceUID: String?,
        profile: VoiceLockProfile?,
    ): VoiceLockDecision {
        precheckFailOpen(stats, activeDeviceUID, profile)?.let { reason ->
            return VoiceLockDecision.Keep(reason)
        }

        val candidates = listOfNotNull(wholeSimilarity, maxSubWindowSimilarity).filter { it.isFinite() }
        val score = candidates.maxOrNull()
            ?: return VoiceLockDecision.Keep(VoiceLockKeepReason.SIMILARITY_UNAVAILABLE)

        return if (score >= theta) {
            VoiceLockDecision.Keep(VoiceLockKeepReason.SPEAKER_MATCHED)
        } else {
            VoiceLockDecision.SuppressStranger(score)
        }
    }

    /**
     * Pure 2-state Viterbi per-word speaker filter over a single-pass dense
     * speaker similarity curve (80 ms steps, 2.0 s sliding-window CMVN).
     * Exact parity with Rust `ramble_core::voice_lock` and Swift `DictationCore`.
     */
    fun viterbiFilterWords(
        enabled: Boolean,
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        profile: VoiceLockProfile?,
        words: List<VoiceLockTimedWord>,
        wholeSimilarity: Float?,
        stepSimilarities: FloatArray?,
        config: VoiceLockWordFilterConfig = VoiceLockWordFilterConfig(),
    ): VoiceLockWordFilterResult {
        if (!enabled) {
            return VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.PROFILE_NOT_READY)
        }
        precheckFailOpen(stats, activeDeviceUID, profile)?.let { reason ->
            return VoiceLockWordFilterResult.PassThrough(reason)
        }
        val wholeSim = wholeSimilarity?.takeIf { it.isFinite() }
            ?: return VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SIMILARITY_UNAVAILABLE)
        val curve = stepSimilarities?.takeIf { it.isNotEmpty() && it.all { v -> v.isFinite() } }
            ?: return VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SIMILARITY_UNAVAILABLE)
        if (words.isEmpty() ||
            !config.stepSeconds.isFinite() || config.stepSeconds <= 0.0 ||
            !config.tdtOnsetCapSeconds.isFinite() || config.tdtOnsetCapSeconds <= 0.0
        ) {
            return VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SIMILARITY_UNAVAILABLE)
        }

        val nSteps = curve.size
        val wordScores = FloatArray(words.size)
        for (i in words.indices) {
            val w = words[i]
            if (!w.startSeconds.isFinite() || !w.endSeconds.isFinite() ||
                w.startSeconds < 0.0 || w.endSeconds < w.startSeconds
            ) {
                return VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SIMILARITY_UNAVAILABLE)
            }
            val t0 = w.startSeconds
            val t1 = min(w.endSeconds, t0 + config.tdtOnsetCapSeconds)
            val lo = floor(t0 / config.stepSeconds).coerceIn(0.0, (nSteps - 1).toDouble()).toInt()
            val hi = ceil(t1 / config.stepSeconds).coerceIn((lo + 1).toDouble(), nSteps.toDouble()).toInt()
            var sum = 0.0
            for (idx in lo until hi) sum += curve[idx].toDouble()
            wordScores[i] = (sum / (hi - lo).toDouble()).toFloat()
        }

        var maxW = Float.NEGATIVE_INFINITY
        var minW = Float.POSITIVE_INFINITY
        for (s in wordScores) {
            if (s > maxW) maxW = s
            if (s < minW) minW = s
        }
        val bestWhole = max(wholeSim, maxW)

        if (bestWhole < config.wholeThreshold) {
            return VoiceLockWordFilterResult.SuppressAll(bestWhole)
        }
        val effValley = if (config.strangerValleyScale > 0f) {
            val valleyFloor = min(config.strangerValleyMin, config.strangerValleyThreshold)
            (bestWhole * config.strangerValleyScale).coerceIn(valleyFloor, config.strangerValleyThreshold)
        } else {
            config.strangerValleyThreshold
        }
        if (bestWhole < config.hiOwnerThreshold ||
            minW >= effValley ||
            (bestWhole - minW) < config.separationMargin
        ) {
            return VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SPEAKER_MATCHED)
        }

        val n = words.size
        val dp0 = DoubleArray(n)
        val dp1 = DoubleArray(n)
        val bt0 = IntArray(n)
        val bt1 = IntArray(n)

        val effLo = if (config.loScale > 0f) {
            val loFloor = min(config.loMin, config.loThreshold)
            (bestWhole * config.loScale).coerceIn(loFloor, config.loThreshold)
        } else {
            config.loThreshold
        }
        val loTh = effLo.toDouble()
        val basePen = config.switchPenalty.toDouble()
        val pauseScale = config.pausePenaltyScale.toDouble()

        for (i in 0 until n) {
            val dur = (words[i].endSeconds - words[i].startSeconds).coerceIn(
                config.minWordDurationSeconds,
                config.maxWordDurationSeconds,
            )
            val e1 = (wordScores[i].toDouble() - loTh) * dur
            val e0 = -e1
            if (i == 0) {
                dp0[0] = e0
                dp1[0] = e1
                bt0[0] = 0
                bt1[0] = 1
            } else {
                val gap = words[i].startSeconds - words[i - 1].endSeconds
                val prevSpan = words[i - 1].endSeconds - words[i - 1].startSeconds
                val hasPause = gap >= config.pauseGapSeconds || prevSpan >= config.tdtStretchedSpanSeconds
                val pen = basePen * if (hasPause) pauseScale else 1.0

                val from0To0 = dp0[i - 1]
                val from1To0 = dp1[i - 1] - pen
                if (from0To0 >= from1To0) {
                    dp0[i] = from0To0 + e0
                    bt0[i] = 0
                } else {
                    dp0[i] = from1To0 + e0
                    bt0[i] = 1
                }

                val from1To1 = dp1[i - 1]
                val from0To1 = dp0[i - 1] - pen
                if (from1To1 >= from0To1) {
                    dp1[i] = from1To1 + e1
                    bt1[i] = 1
                } else {
                    dp1[i] = from0To1 + e1
                    bt1[i] = 0
                }
            }
        }

        val state = IntArray(n)
        state[n - 1] = if (dp1[n - 1] >= dp0[n - 1]) 1 else 0
        for (i in n - 2 downTo 0) {
            state[i] = if (state[i + 1] == 1) bt1[i + 1] else bt0[i + 1]
        }

        val kept = ArrayList<Int>(n)
        for (i in 0 until n) {
            if (state[i] == 1) kept.add(i)
        }
        return when {
            kept.isEmpty() -> VoiceLockWordFilterResult.SuppressAll(bestWhole)
            kept.size == n -> VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SPEAKER_MATCHED)
            else -> VoiceLockWordFilterResult.KeepSubset(kept)
        }
    }

    companion object {
        const val EMBEDDING_DIMENSION = 256
        const val DEFAULT_THETA = 0.20f
        const val DEFAULT_REQUIRED_ENROLLED_SECONDS = 12.0
        const val DEFAULT_MIN_VOICED_SECONDS = 0.45
        const val DEFAULT_QUIET_FLOOR_DBFS = -78.0
        const val DEFAULT_WHISPER_VOICING_CEILING = 0.85
        const val DEFAULT_WHISPER_FLATNESS_FLOOR = 0.22
        const val DEFAULT_MIN_ENROLLMENT_VOICED_SECONDS = 1.5
        const val DEFAULT_MIN_ENROLLMENT_RMS_DBFS = -48.0
        const val DEFAULT_MAX_ENROLLMENT_SPECTRAL_FLATNESS = 0.25
        const val DEFAULT_MIN_ENROLLMENT_CONSISTENCY = 0.40f
        const val SAMPLE_RATE = 16_000
        const val MINIMUM_VOICE_EMBEDDING_SAMPLES = 5_600

        /**
         * Pure Kotlin active-frame audio analyzer matching macOS `VoiceLockGate.analyzeAudio`:
         * 25 ms frames, 10 ms hop, 95th-percentile active-frame gate, 512-point Hann FFT
         * voicing ratio (80–450 Hz / 1500–6000 Hz) and spectral flatness (300–6000 Hz).
         */
        fun analyzeAudio(samples: FloatArray, sampleRate: Int = SAMPLE_RATE): VoiceLockAudioStats {
            val silent = VoiceLockAudioStats(
                rmsDBFS = -90.0,
                voicingRatio = 0.0,
                spectralFlatness = 1.0,
                voicedSeconds = 0.0,
            )
            if (sampleRate <= 0) return silent
            val sr = sampleRate.toDouble()
            val frameLength = (0.025 * sr).toInt()
            val hopLength = max(1, (0.010 * sr).toInt())
            if (frameLength <= 0 || samples.size < frameLength) return silent

            val frameCount = 1 + (samples.size - frameLength) / hopLength
            val frameMeanSq = DoubleArray(frameCount)
            val frameRMS = DoubleArray(frameCount)
            val invFrameLen = 1.0 / frameLength.toDouble()

            for (f in 0 until frameCount) {
                val start = f * hopLength
                var sumSq = 0.0
                for (i in 0 until frameLength) {
                    val s = samples[start + i].toDouble()
                    sumSq += s * s
                }
                val meanSq = sumSq * invFrameLen
                frameMeanSq[f] = meanSq
                frameRMS[f] = sqrt(meanSq + 1e-12)
            }

            val peakRMS = percentile95(frameRMS)
            val activeThreshold = max(peakRMS * 0.20, 1e-4)

            val activeIndices = ArrayList<Int>(frameCount)
            for (f in 0 until frameCount) {
                if (frameRMS[f] >= activeThreshold) activeIndices.add(f)
            }

            val voicedSeconds = (activeIndices.size.toDouble() * hopLength.toDouble()) / sr
            val analyzedIndices = if (activeIndices.size >= 3) {
                activeIndices
            } else {
                List(frameCount) { it }
            }

            var activeSumMeanSq = 0.0
            for (idx in analyzedIndices) activeSumMeanSq += frameMeanSq[idx]
            val activeRMS = sqrt(activeSumMeanSq / analyzedIndices.size.toDouble() + 1e-12)
            val rmsDBFS = 20.0 * log10(max(activeRMS, 1e-6))

            val maxFFTFrames = 400
            val fftIndices = if (analyzedIndices.size <= maxFFTFrames) {
                analyzedIndices
            } else {
                val last = (analyzedIndices.size - 1).toDouble()
                List(maxFFTFrames) { i ->
                    val pos = ((i.toDouble() * last) / (maxFFTFrames - 1).toDouble()).roundToInt()
                    analyzedIndices[pos]
                }
            }

            var fftSize = 512
            while (fftSize < frameLength) fftSize = fftSize shl 1
            val halfBins = fftSize / 2
            val freqStep = sr / fftSize.toDouble()

            val lowBins = ArrayList<Int>()
            val highBins = ArrayList<Int>()
            val flatnessBins = ArrayList<Int>()
            for (k in 0..halfBins) {
                val freq = k.toDouble() * freqStep
                if (freq in 80.0..450.0) lowBins.add(k)
                if (freq in 1500.0..6000.0) highBins.add(k)
                if (freq in 300.0..6000.0) flatnessBins.add(k)
            }

            val denom = max(1, frameLength - 1).toDouble()
            val window = DoubleArray(frameLength) { n ->
                0.5 - 0.5 * cos(2.0 * PI * n.toDouble() / denom)
            }

            val plan = Radix2FFT(fftSize)
            val re = DoubleArray(fftSize)
            val im = DoubleArray(fftSize)

            var lowEnergySum = 0.0
            var highEnergySum = 0.0
            var flatnessSum = 0.0

            for (frameIndex in fftIndices) {
                val start = frameIndex * hopLength
                for (n in 0 until frameLength) {
                    re[n] = samples[start + n].toDouble() * window[n]
                    im[n] = 0.0
                }
                for (n in frameLength until fftSize) {
                    re[n] = 0.0
                    im[n] = 0.0
                }
                plan.forward(re, im)

                for (k in lowBins) {
                    lowEnergySum += re[k] * re[k] + im[k] * im[k] + 1e-12
                }
                for (k in highBins) {
                    highEnergySum += re[k] * re[k] + im[k] * im[k] + 1e-12
                }
                if (flatnessBins.isNotEmpty()) {
                    var logSum = 0.0
                    var arithSum = 0.0
                    for (k in flatnessBins) {
                        val p = re[k] * re[k] + im[k] * im[k] + 1e-12
                        logSum += ln(p)
                        arithSum += p
                    }
                    val invBand = 1.0 / flatnessBins.size.toDouble()
                    val geomMean = exp(logSum * invBand)
                    val arithMean = arithSum * invBand
                    if (arithMean > 0.0) {
                        flatnessSum += geomMean / arithMean
                    }
                }
            }

            val analyzedCount = fftIndices.size.toDouble()
            val lowMean = if (lowBins.isEmpty()) 0.0 else lowEnergySum / (analyzedCount * lowBins.size.toDouble())
            val highMean = if (highBins.isEmpty()) 1e-12 else highEnergySum / (analyzedCount * highBins.size.toDouble())
            val voicingRatio = lowMean / max(highMean, 1e-12)
            val spectralFlatness = if (flatnessBins.isEmpty()) 1.0 else flatnessSum / analyzedCount

            return VoiceLockAudioStats(
                rmsDBFS = rmsDBFS,
                voicingRatio = voicingRatio,
                spectralFlatness = spectralFlatness,
                voicedSeconds = voicedSeconds,
            )
        }

        private fun percentile95(values: DoubleArray): Double {
            if (values.isEmpty()) return 0.0
            val sorted = values.copyOf()
            sorted.sort()
            val position = 0.95 * (sorted.size - 1).toDouble()
            val lower = floor(position).toInt()
            val upper = min(sorted.size - 1, lower + 1)
            val fraction = position - lower.toDouble()
            return sorted[lower] + fraction * (sorted[upper] - sorted[lower])
        }
    }
}

private class Radix2FFT(private val size: Int) {
    private val bitReverse = IntArray(size)
    private val cosTable = DoubleArray(size / 2)
    private val sinTable = DoubleArray(size / 2)

    init {
        val bits = Integer.numberOfTrailingZeros(size)
        for (i in 0 until size) {
            var x = i
            var r = 0
            for (b in 0 until bits) {
                r = (r shl 1) or (x and 1)
                x = x ushr 1
            }
            bitReverse[i] = r
        }
        val half = size / 2
        for (k in 0 until half) {
            val angle = -2.0 * PI * k.toDouble() / size.toDouble()
            cosTable[k] = cos(angle)
            sinTable[k] = sin(angle)
        }
    }

    fun forward(re: DoubleArray, im: DoubleArray) {
        for (i in 0 until size) {
            val j = bitReverse[i]
            if (i < j) {
                val tr = re[i]
                re[i] = re[j]
                re[j] = tr
                val ti = im[i]
                im[i] = im[j]
                im[j] = ti
            }
        }
        var len = 2
        while (len <= size) {
            val half = len ushr 1
            val step = size / len
            var i = 0
            while (i < size) {
                var tableIdx = 0
                for (j in 0 until half) {
                    val wr = cosTable[tableIdx]
                    val wi = sinTable[tableIdx]
                    tableIdx += step
                    val u = i + j
                    val v = u + half
                    val tr = wr * re[v] - wi * im[v]
                    val ti = wr * im[v] + wi * re[v]
                    re[v] = re[u] - tr
                    im[v] = im[u] - ti
                    re[u] += tr
                    im[u] += ti
                }
                i += len
            }
            len = len shl 1
        }
    }
}

/** The file, in the shape the other apps write it. */
@Serializable
private data class VoiceLockProfileArchive(
    val version: Int = 2,
    val profiles: Map<String, VoiceLockProfile> = emptyMap(),
    val lastUpdatedKey: String? = null,
)

/** The known voice a take is compared with, on whatever microphone. As `VoiceLockReference.swift`. */
object VoiceLockReference {
    const val DEFAULT_DEVICE_KEY = "__default__"

    private val NUMBERED_ROUTE = Regex("""(\d+):\d+:(.*)""")

    /**
     * One microphone's name. Android numbers its devices anew when the phone starts, so
     * "15:3:bottom" and "15:21:bottom" are the same one.
     */
    fun deviceKey(deviceUID: String?): String {
        val uid = deviceUID?.takeIf { it.isNotBlank() } ?: return DEFAULT_DEVICE_KEY
        return NUMBERED_ROUTE.matchEntire(uid)?.let { "${it.groupValues[1]}:${it.groupValues[2]}" } ?: uid
    }

    /**
     * The voice taught on this microphone (versions up to 1.9 kept one for each), or else the one
     * taught last. Null before any voice is known.
     */
    fun choose(
        voices: Map<String, VoiceLockProfile>,
        activeDeviceUID: String?,
        requiredSeconds: Double = VoiceLockGate.DEFAULT_REQUIRED_ENROLLED_SECONDS,
    ): VoiceLockProfile? =
        voices[deviceKey(activeDeviceUID)]?.takeIf { it.isReady(requiredSeconds) }
            ?: voices.values.filter { it.isReady(requiredSeconds) }.maxByOrNull { it.updatedAt }
}

/**
 * Strictly on-device private JSON store for `voice-lock-profile.json`.
 * Never backed up (`allowBackup="false"`) and removable in one tap.
 */
class VoiceLockProfileStore(val file: File) {
    private val json = Json {
        prettyPrint = true
        ignoreUnknownKeys = true
    }

    private fun isValid(profile: VoiceLockProfile): Boolean =
        profile.embedding.size == VoiceLockGate.EMBEDDING_DIMENSION &&
            profile.embedding.all { it.isFinite() } &&
            profile.enrolledSeconds.isFinite()

    /** Everything that is kept, under the microphone it was heard on. Throws when a file that is there cannot be used. */
    fun load(): Map<String, VoiceLockProfile> {
        if (!file.exists()) return emptyMap()
        val raw = file.readText()
        val kept = if ("profiles" in json.parseToJsonElement(raw).jsonObject) {
            json.decodeFromString<VoiceLockProfileArchive>(raw).profiles.values
        } else {
            // The first versions kept a single voice and no list.
            listOf(json.decodeFromString<VoiceLockProfile>(raw))
        }
        val usable = kept.filter(::isValid)
        if (usable.isEmpty() && kept.isNotEmpty()) throw IOException("no voice in the file can be used")
        return usable.sortedBy { it.updatedAt }.associateBy { VoiceLockReference.deviceKey(it.enrolledDeviceUID) }
    }

    /** Puts these voices in the place of all that is kept, in one step. If that fails, the file that was there stays. */
    fun save(voices: Map<String, VoiceLockProfile>) {
        val archive = VoiceLockProfileArchive(
            profiles = voices,
            lastUpdatedKey = voices.maxByOrNull { it.value.updatedAt }?.key,
        )
        val folder = file.absoluteFile.parentFile
        folder?.mkdirs()
        val fresh = File(folder, "${file.name}$UNFINISHED${System.nanoTime()}")
        try {
            FileOutputStream(fresh).use { out ->
                out.write(json.encodeToString(archive).toByteArray())
                out.fd.sync()
            }
            if (!fresh.renameTo(file)) throw IOException("the voice could not be put in place")
        } catch (failure: Throwable) {
            fresh.delete()
            throw failure
        }
    }

    /** Deletes the voice, with whatever a write that was cut off left of it. */
    fun clear() {
        file.absoluteFile.parentFile?.listFiles { _, name -> name.startsWith(file.name + UNFINISHED) }?.forEach { it.delete() }
        if (file.exists() && !file.delete()) throw IOException("the voice could not be deleted")
    }

    private companion object {
        const val UNFINISHED = ".tmp."
    }
}

/** What is kept of the person's voice: one voice taught to the end, or the beginnings of one. */
data class KeptVoices(
    val voices: Map<String, VoiceLockProfile> = emptyMap(),
    /** The file is there and cannot be read. It stays until the voice is taught again or deleted. */
    val unreadable: Boolean = false,
) {
    /** Taught once, a voice counts on every microphone. */
    val isKnown: Boolean
        get() = voices.values.any { it.isReady }

    val isEmpty: Boolean
        get() = voices.isEmpty() && !unreadable

    /** How much of a voice that is not known yet was heard on this microphone, or lately when none has been open. */
    fun begunSeconds(activeDeviceUID: String?): Double {
        val begun = if (activeDeviceUID == null) {
            voices.values.maxByOrNull { it.updatedAt }
        } else {
            voices[VoiceLockReference.deviceKey(activeDeviceUID)]
        }
        return begun?.enrolledSeconds ?: 0.0
    }
}

/** One teaching of the voice, from Start until all of it is known or the page is closed. */
class VoiceLockLesson internal constructor(
    /** Something is kept that this voice will replace. It stays as it is until this one is whole. */
    internal val replaces: Boolean,
    internal var taught: VoiceLockProfile?,
) {
    val seconds: Double
        get() = taught?.enrolledSeconds ?: 0.0
}

/**
 * Coordinates Voice Lock teaching and gating on Android. A voice is taught once and compared on every
 * microphone. A dictation never changes a voice that is known; only teaching does.
 */
class VoiceLockController(
    private val store: VoiceLockProfileStore,
    private val embedder: VoiceEmbedder,
) {
    private val gate = VoiceLockGate()
    private val lock = Any()
    private var resetGeneration: Long = 0L

    private val _kept = MutableStateFlow(
        runCatching { KeptVoices(store.load()) }.getOrElse { KeptVoices(unreadable = true) },
    )
    val kept: StateFlow<KeptVoices> = _kept.asStateFlow()

    val isModelReady: Boolean
        get() = embedder.isAvailable

    val knowsVoice: Boolean
        get() = _kept.value.isKnown

    fun reset() {
        synchronized(lock) {
            resetGeneration++
            // What could not be deleted still shows in Settings, to be deleted.
            if (runCatching { store.clear() }.isSuccess) _kept.value = KeptVoices()
        }
    }

    /**
     * Starts teaching. It goes on where the last one stopped on this microphone, or begins anew when
     * a voice is known already.
     */
    fun beginLesson(activeDeviceUID: String?): VoiceLockLesson {
        val kept = _kept.value
        val replaces = kept.unreadable || kept.isKnown
        return VoiceLockLesson(
            replaces = replaces,
            taught = if (replaces) null else kept.voices[VoiceLockReference.deviceKey(activeDeviceUID)],
        )
    }

    /**
     * Adds one 16 kHz mono piece to a lesson, without the speech model or Voice Lock being on. Once
     * the voice is whole it is the only one that is kept. [isWanted] is asked last, so that a page
     * that was closed meanwhile changes nothing.
     */
    fun teach(
        lesson: VoiceLockLesson,
        samples16k: FloatArray,
        activeDeviceUID: String?,
        isWanted: () -> Boolean = { true },
    ): VoiceLockEnrollResult {
        if (samples16k.isEmpty() || !embedder.isAvailable) {
            return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_SHORT)
        }
        val stats = VoiceLockGate.analyzeAudio(samples16k, VoiceLockGate.SAMPLE_RATE)
        gate.diagnoseEnrollmentCandidate(stats)?.let { return VoiceLockEnrollResult.Rejected(it) }
        val embedding = embedder.embed(samples16k)
            ?: return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_SHORT)
        val read = stats.readAloud(samples16k.size.toDouble() / VoiceLockGate.SAMPLE_RATE)
        return synchronized(lock) {
            if (!isWanted()) return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_SHORT)
            val result = add(lesson.taught, embedding, read, activeDeviceUID)
            if (result is VoiceLockEnrollResult.Accepted) {
                if ((result.profile.isReady || !lesson.replaces) && !keep(result.profile)) {
                    return VoiceLockEnrollResult.NotSaved
                }
                lesson.taught = result.profile
            }
            result
        }
    }

    private fun add(
        voice: VoiceLockProfile?,
        embedding: FloatArray,
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
    ): VoiceLockEnrollResult =
        gate.enrollChecked(
            profile = voice,
            embedding = embedding,
            stats = stats,
            // The same microphone, under the number it had when the voice was begun.
            activeDeviceUID = if (heardOn(voice, activeDeviceUID)) voice?.enrolledDeviceUID else activeDeviceUID,
        )

    /**
     * A voice that is taught to the end is the only one. Until then its beginning is kept beside
     * whatever else there is. False when it could not be saved: then nothing has changed.
     */
    private fun keep(voice: VoiceLockProfile): Boolean {
        val own = mapOf(VoiceLockReference.deviceKey(voice.enrolledDeviceUID) to voice)
        val voices = if (voice.isReady) own else _kept.value.voices + own
        if (runCatching { store.save(voices) }.isFailure) return false
        _kept.value = KeptVoices(voices)
        return true
    }

    private fun heardOn(voice: VoiceLockProfile?, activeDeviceUID: String?): Boolean =
        voice != null &&
            VoiceLockReference.deviceKey(voice.enrolledDeviceUID) == VoiceLockReference.deviceKey(activeDeviceUID)

    fun close() {
        (embedder as? AutoCloseable)?.close()
    }

    private sealed interface PrecheckOutcome {
        data class FailOpen(val reason: VoiceLockKeepReason) : PrecheckOutcome
        data class Ready(val profile: VoiceLockProfile, val stats: VoiceLockAudioStats) : PrecheckOutcome
    }

    private fun precheckAndMaybeEnroll(
        enabled: Boolean,
        samples16k: FloatArray,
        activeDeviceUID: String?,
    ): PrecheckOutcome {
        if (!enabled) {
            return PrecheckOutcome.FailOpen(VoiceLockKeepReason.PROFILE_NOT_READY)
        }
        if (!embedder.isAvailable || samples16k.isEmpty()) {
            return PrecheckOutcome.FailOpen(VoiceLockKeepReason.SIMILARITY_UNAVAILABLE)
        }

        val (kept, generation) = synchronized(lock) { _kept.value to resetGeneration }
        val stats = VoiceLockGate.analyzeAudio(samples16k, VoiceLockGate.SAMPLE_RATE)
        val voice = VoiceLockReference.choose(kept.voices, activeDeviceUID)
        if (voice == null) {
            // No voice is known yet: the first clean takes teach it. A file that cannot be read may
            // hold the voice, so nobody else's may take its place unasked.
            if (!kept.unreadable && gate.isCleanEnrollmentCandidate(stats)) {
                learn(samples16k, stats, activeDeviceUID, generation)
            }
            return PrecheckOutcome.FailOpen(VoiceLockKeepReason.PROFILE_NOT_READY)
        }
        // The voice is compared on the terms of the microphone that taught it.
        val failOpenReason = gate.precheckFailOpen(stats, voice.enrolledDeviceUID, voice)
            ?: return PrecheckOutcome.Ready(profile = voice, stats = stats)
        return PrecheckOutcome.FailOpen(failOpenReason)
    }

    /** Adds a clean take to a voice that is not known yet. */
    private fun learn(samples16k: FloatArray, stats: VoiceLockAudioStats, activeDeviceUID: String?, generation: Long) {
        val embedding = embedder.embed(samples16k) ?: return
        synchronized(lock) {
            if (resetGeneration != generation || knowsVoice) return
            val begun = _kept.value.voices[VoiceLockReference.deviceKey(activeDeviceUID)]
            val result = add(begun, embedding, stats, activeDeviceUID)
            if (result is VoiceLockEnrollResult.Accepted) keep(result.profile)
        }
    }

    /**
     * Evaluates one recognized take at 16 kHz mono PCM without altering audio.
     * While no voice is known, clean solo speech teaches it.
     */
    fun evaluateAndMaybeEnroll(
        enabled: Boolean,
        samples16k: FloatArray,
        activeDeviceUID: String?,
    ): VoiceLockDecision {
        val ready = when (val outcome = precheckAndMaybeEnroll(enabled, samples16k, activeDeviceUID)) {
            is PrecheckOutcome.FailOpen -> return VoiceLockDecision.Keep(outcome.reason)
            is PrecheckOutcome.Ready -> outcome
        }
        val similarity = embedder.similarity(samples16k, ready.profile.embedding.toFloatArray())
        return gate.evaluate(
            stats = ready.stats,
            wholeSimilarity = similarity?.whole,
            maxSubWindowSimilarity = similarity?.maxSubWindow,
            activeDeviceUID = ready.profile.enrolledDeviceUID,
            profile = ready.profile,
        )
    }

    /**
     * Computes in-encoder Target-Speaker conditioning inputs (`emb256` +
     * row-major `[T * 4]` 80 ms FDDT features) when Voice Lock is enabled, speaker
     * weights are available, and the voice was taught on this very microphone.
     * On any other it returns `null` with zero work, as on the Mac: the words are
     * compared with the voice after they are written.
     */
    fun prepareSpeakerConditioning(
        enabled: Boolean,
        samples16k: FloatArray,
        activeDeviceUID: String?,
    ): Pair<FloatArray, FloatArray>? {
        if (!enabled || samples16k.isEmpty() || !embedder.isAvailable) return null
        val voice = VoiceLockReference.choose(_kept.value.voices, activeDeviceUID)
        if (voice == null || !heardOn(voice, activeDeviceUID)) return null
        val voiceprint = VoiceLockMath.l2Normalize(voice.embedding.toFloatArray()) ?: return null
        val fddt = embedder.buildFddt(samples16k, voiceprint) ?: return null
        return voiceprint to fddt
    }

    /**
     * Evaluates timed words from one recognized take using single-pass dense
     * speaker scanning + 2-state Viterbi filtering, learning from clean solo takes
     * while no voice is known and falling back cleanly to whole-take gating when
     * word timings or dense scan curves are absent.
     * Guarantees byte-identical `PassThrough` when disabled or unenrolled.
     */
    fun filterWordsAndMaybeEnroll(
        enabled: Boolean,
        samples16k: FloatArray,
        words: List<VoiceLockTimedWord>,
        activeDeviceUID: String?,
        config: VoiceLockWordFilterConfig = VoiceLockWordFilterConfig(),
    ): VoiceLockWordFilterResult {
        val ready = when (val outcome = precheckAndMaybeEnroll(enabled, samples16k, activeDeviceUID)) {
            is PrecheckOutcome.FailOpen -> return VoiceLockWordFilterResult.PassThrough(outcome.reason)
            is PrecheckOutcome.Ready -> outcome
        }
        val voiceprint = ready.profile.embedding.toFloatArray()

        if (words.isNotEmpty()) {
            val scanned = embedder.scan(samples16k, voiceprint)
            if (scanned != null) {
                return gate.viterbiFilterWords(
                    enabled = true,
                    stats = ready.stats,
                    activeDeviceUID = ready.profile.enrolledDeviceUID,
                    profile = ready.profile,
                    words = words,
                    wholeSimilarity = scanned.wholeSimilarity,
                    stepSimilarities = scanned.stepSimilarities,
                    config = config,
                )
            }
        }

        val similarity = embedder.similarity(samples16k, voiceprint)
        return when (
            val decision = gate.evaluate(
                stats = ready.stats,
                wholeSimilarity = similarity?.whole,
                maxSubWindowSimilarity = similarity?.maxSubWindow,
                activeDeviceUID = ready.profile.enrolledDeviceUID,
                profile = ready.profile,
            )
        ) {
            is VoiceLockDecision.Keep -> VoiceLockWordFilterResult.PassThrough(decision.reason)
            is VoiceLockDecision.SuppressStranger -> VoiceLockWordFilterResult.SuppressAll(decision.score)
        }
    }
}
