package com.waiwai.openramble.model

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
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
)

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

/** Result of evaluating a single sample for active Voice Lock teaching. */
sealed interface VoiceLockEnrollResult {
    data class Accepted(val profile: VoiceLockProfile) : VoiceLockEnrollResult
    data class Rejected(val reason: VoiceLockEnrollmentRejection) : VoiceLockEnrollResult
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
        is VoiceLockEnrollResult.Rejected -> null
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

/**
 * Strictly on-device private JSON store for `voice-lock-profile.json`.
 * Never backed up (`allowBackup="false"`) and removable in one tap.
 */
@Serializable
private data class VoiceLockProfileArchive(
    val version: Int = 2,
    val profiles: Map<String, VoiceLockProfile> = emptyMap(),
    val lastUpdatedKey: String? = null,
)

class VoiceLockProfileStore(val file: File) {
    private val json = Json {
        prettyPrint = true
        ignoreUnknownKeys = true
    }

    private fun isValid(profile: VoiceLockProfile): Boolean =
        profile.embedding.size == VoiceLockGate.EMBEDDING_DIMENSION &&
            profile.embedding.all { it.isFinite() } &&
            profile.enrolledSeconds.isFinite()

    fun loadAll(): Map<String, VoiceLockProfile> {
        if (!file.isFile) return emptyMap()
        val raw = runCatching { file.readText() }.getOrNull() ?: return emptyMap()
        val archive = runCatching { json.decodeFromString<VoiceLockProfileArchive>(raw) }.getOrNull()
        if (archive != null && archive.profiles.isNotEmpty()) {
            return archive.profiles.filterValues(::isValid).entries
                .sortedBy { it.value.updatedAt }
                .associate { deviceKey(it.key) to it.value }
        }
        val legacy = runCatching { json.decodeFromString<VoiceLockProfile>(raw) }.getOrNull()
            ?: return emptyMap()
        if (!isValid(legacy)) return emptyMap()
        return mapOf(deviceKey(legacy.enrolledDeviceUID) to legacy)
    }

    fun load(deviceUID: String?): VoiceLockProfile? = loadAll()[deviceKey(deviceUID)]

    fun load(): VoiceLockProfile? {
        if (!file.isFile) return null
        val raw = runCatching { file.readText() }.getOrNull() ?: return null
        val archive = runCatching { json.decodeFromString<VoiceLockProfileArchive>(raw) }.getOrNull()
        if (archive != null && archive.profiles.isNotEmpty()) {
            val valid = archive.profiles.filterValues(::isValid)
            val preferred = archive.lastUpdatedKey?.let { valid[it] }
            return preferred ?: valid.values.maxByOrNull { it.updatedAt }
        }
        val parsed = runCatching { json.decodeFromString<VoiceLockProfile>(raw) }.getOrNull()
            ?: return null
        if (!isValid(parsed)) return null
        return parsed
    }

    fun save(profile: VoiceLockProfile) {
        val current = loadAll().toMutableMap()
        val key = deviceKey(profile.enrolledDeviceUID)
        current[key] = profile
        writeArchive(VoiceLockProfileArchive(version = 2, profiles = current, lastUpdatedKey = key))
    }

    fun clearDevice(deviceUID: String?) {
        val current = loadAll().toMutableMap()
        if (current.remove(deviceKey(deviceUID)) == null) return
        if (current.isEmpty()) {
            clear()
        } else {
            val latestKey = current.entries.maxByOrNull { it.value.updatedAt }?.key
            writeArchive(VoiceLockProfileArchive(version = 2, profiles = current, lastUpdatedKey = latestKey))
        }
    }

    private fun writeArchive(archive: VoiceLockProfileArchive) {
        file.parentFile?.mkdirs()
        val temp = File(file.parentFile, "${file.name}.tmp.${System.nanoTime()}")
        temp.writeText(json.encodeToString(archive))
        if (!temp.renameTo(file)) {
            file.writeText(temp.readText())
            temp.delete()
        }
    }

    fun clear() {
        if (file.exists()) {
            file.delete()
        }
    }

    companion object {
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
    }
}

/**
 * Coordinates Pause-Only Voice Lock enrollment, gating, and per-microphone profiles on Android.
 */
class VoiceLockController(
    private val store: VoiceLockProfileStore,
    private val embedder: VoiceEmbedder,
    private val gate: VoiceLockGate = VoiceLockGate(),
) {
    private val lock = Any()
    private var resetGeneration: Long = 0L

    private val _profiles = MutableStateFlow(store.loadAll())
    val profiles: StateFlow<Map<String, VoiceLockProfile>> = _profiles.asStateFlow()

    private val _profile = MutableStateFlow(store.load())
    val profile: StateFlow<VoiceLockProfile?> = _profile.asStateFlow()

    val isModelReady: Boolean
        get() = embedder.isAvailable

    val hasEnrolledVoice: Boolean
        get() = _profiles.value.values.any { it.isReady(gate.requiredEnrolledSeconds) }

    val isProfileReady: Boolean
        get() = _profile.value?.isReady(gate.requiredEnrolledSeconds) == true

    fun profileForDevice(deviceUID: String?): VoiceLockProfile? {
        val key = VoiceLockProfileStore.deviceKey(deviceUID)
        return synchronized(lock) { _profiles.value[key] }
    }

    fun isProfileReady(activeDeviceUID: String?): Boolean =
        profileForDevice(activeDeviceUID)?.isReady(gate.requiredEnrolledSeconds) == true

    /** The voice the next dictation goes by. Until a microphone has been open, the one learned last. */
    fun expectedProfile(activeDeviceUID: String?): VoiceLockProfile? =
        if (activeDeviceUID == null) _profile.value else profileForDevice(activeDeviceUID)

    fun knowsVoice(activeDeviceUID: String?): Boolean =
        isModelReady && expectedProfile(activeDeviceUID)?.isReady(gate.requiredEnrolledSeconds) == true

    fun reset() {
        synchronized(lock) {
            resetGeneration++
            store.clear()
            _profiles.value = emptyMap()
            _profile.value = null
        }
    }

    fun reset(deviceUID: String?) {
        synchronized(lock) {
            resetGeneration++
            store.clearDevice(deviceUID)
            val reloaded = store.loadAll()
            _profiles.value = reloaded
            _profile.value = store.load()
        }
    }

    /**
     * Actively enrolls one 16 kHz mono teaching chunk without requiring the
     * speech model or Voice Lock to be enabled beforehand.
     */
    fun enrollTeachingChunk(
        samples16k: FloatArray,
        activeDeviceUID: String?,
        fresh: Boolean = false,
    ): VoiceLockEnrollResult {
        if (samples16k.isEmpty() || !embedder.isAvailable) {
            return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_SHORT)
        }
        if (fresh) {
            reset(activeDeviceUID)
        }
        val stats = VoiceLockGate.analyzeAudio(samples16k, VoiceLockGate.SAMPLE_RATE)
        val acousticIssue = gate.diagnoseEnrollmentCandidate(stats)
        if (acousticIssue != null) {
            return VoiceLockEnrollResult.Rejected(acousticIssue)
        }
        val embedding = embedder.embed(samples16k)
            ?: return VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_SHORT)
        val key = VoiceLockProfileStore.deviceKey(activeDeviceUID)
        return synchronized(lock) {
            val existing = _profiles.value[key]
            val result = gate.enrollChecked(existing, embedding, stats, activeDeviceUID)
            if (result is VoiceLockEnrollResult.Accepted) {
                runCatching { store.save(result.profile) }
                    .onSuccess {
                        val next = _profiles.value.toMutableMap()
                        next[key] = result.profile
                        _profiles.value = next
                        _profile.value = result.profile
                    }
            }
            result
        }
    }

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

        val key = VoiceLockProfileStore.deviceKey(activeDeviceUID)
        val (currentProfile, hadOtherDeviceProfile, generation) = synchronized(lock) {
            val map = _profiles.value
            Triple(map[key], map.isNotEmpty() && !map.containsKey(key), resetGeneration)
        }
        val stats = VoiceLockGate.analyzeAudio(samples16k, VoiceLockGate.SAMPLE_RATE)

        val failOpenReason = if (currentProfile == null && hadOtherDeviceProfile) {
            VoiceLockKeepReason.MICROPHONE_CHANGED
        } else {
            gate.precheckFailOpen(stats, activeDeviceUID, currentProfile)
        }
        if (failOpenReason != null) {
            if (!hasEnrolledVoice && (failOpenReason == VoiceLockKeepReason.PROFILE_NOT_READY ||
                    failOpenReason == VoiceLockKeepReason.MICROPHONE_CHANGED) &&
                gate.isCleanEnrollmentCandidate(stats)
            ) {
                val embedding = embedder.embed(samples16k)
                if (embedding != null) {
                    synchronized(lock) {
                        if (resetGeneration == generation) {
                            val existingForDevice = _profiles.value[key]
                            val updated = gate.enroll(
                                profile = existingForDevice,
                                embedding = embedding,
                                stats = stats,
                                activeDeviceUID = activeDeviceUID,
                            )
                            if (updated != null) {
                                runCatching { store.save(updated) }
                                    .onSuccess {
                                        val nextMap = _profiles.value.toMutableMap()
                                        nextMap[key] = updated
                                        _profiles.value = nextMap
                                        _profile.value = updated
                                    }
                            }
                        }
                    }
                }
            }
            return PrecheckOutcome.FailOpen(failOpenReason)
        }

        val enrolled = currentProfile
            ?: return PrecheckOutcome.FailOpen(VoiceLockKeepReason.PROFILE_NOT_READY)
        return PrecheckOutcome.Ready(profile = enrolled, stats = stats)
    }

    /**
     * Evaluates one recognized take at 16 kHz mono PCM without altering audio.
     * Enrolls clean solo speech when below 12 s (or learns a separate profile
     * for a new microphone without erasing previously learned microphones).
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
            activeDeviceUID = activeDeviceUID,
            profile = ready.profile,
        )
    }

    /**
     * Computes in-encoder Target-Speaker conditioning inputs (`emb256` +
     * row-major `[T * 4]` 80 ms FDDT features) when Voice Lock is enabled, the
     * profile is ready on `activeDeviceUID`, and speaker weights are available.
     * Returns `null` with zero work when disabled, unenrolled, or on a new mic.
     */
    fun prepareSpeakerConditioning(
        enabled: Boolean,
        samples16k: FloatArray,
        activeDeviceUID: String?,
    ): Pair<FloatArray, FloatArray>? {
        if (!enabled || samples16k.isEmpty() || !embedder.isAvailable) return null
        val currentProfile = profileForDevice(activeDeviceUID) ?: return null
        if (!currentProfile.isReady(gate.requiredEnrolledSeconds) ||
            currentProfile.enrolledDeviceUID != activeDeviceUID
        ) {
            return null
        }
        val voiceprint = VoiceLockMath.l2Normalize(currentProfile.embedding.toFloatArray()) ?: return null
        val fddt = embedder.buildFddt(samples16k, voiceprint) ?: return null
        return voiceprint to fddt
    }

    /**
     * Evaluates timed words from one recognized take using single-pass dense
     * speaker scanning + 2-state Viterbi filtering, enrolling clean solo takes
     * when below 12 s (or after a microphone switch) and falling back cleanly
     * to whole-take gating when word timings or dense scan curves are absent.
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
                    activeDeviceUID = activeDeviceUID,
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
                activeDeviceUID = activeDeviceUID,
                profile = ready.profile,
            )
        ) {
            is VoiceLockDecision.Keep -> VoiceLockWordFilterResult.PassThrough(decision.reason)
            is VoiceLockDecision.SuppressStranger -> VoiceLockWordFilterResult.SuppressAll(decision.score)
        }
    }
}
