package com.waiwai.openramble.system

import kotlin.math.abs
import kotlin.math.min
import kotlin.math.sqrt
import kotlin.math.tanh

/**
 * Adaptive soft-limited quiet gain lift for True Whisper Mode (#5).
 *
 * Raises hushed/whispered speech smoothly toward recognizer-friendly RMS while
 * leaving digital silence, steady sub-floor noise, and ordinary speaking levels
 * untouched, with a smooth tanh soft limiter preventing clipping above 0 dBFS.
 */
object WhisperGain {
    const val NOISE_FLOOR_RMS = 0.0005f // ~ -66 dBFS
    const val WHISPER_UPPER_RMS = 0.045f // ~ -27 dBFS
    const val TARGET_RMS = 0.08f // ~ -22 dBFS
    const val MAX_GAIN = 12.0f // ~ +21.6 dB
    const val SOFT_CLIP_KNEE = 0.85f

    /** Computes the adaptive linear gain multiplier for a buffer of PCM samples. */
    fun computeGain(samples: FloatArray): Float {
        if (samples.isEmpty()) return 1.0f
        var sumSq = 0.0
        for (s in samples) {
            if (s.isFinite()) sumSq += (s * s).toDouble()
        }
        val rms = sqrt(sumSq / samples.size).toFloat()
        if (!rms.isFinite() || rms < NOISE_FLOOR_RMS || rms >= WHISPER_UPPER_RMS) {
            return 1.0f
        }
        return min(MAX_GAIN, TARGET_RMS / rms).coerceAtLeast(1.0f)
    }

    /** Applies soft-limited whisper lift to [samples] when [enabled] is true. */
    fun apply(samples: FloatArray, enabled: Boolean): FloatArray {
        if (!enabled || samples.isEmpty()) return samples
        val gain = computeGain(samples)
        if (gain <= 1.001f) return samples
        return FloatArray(samples.size) { i -> softLimit(samples[i] * gain) }
    }

    /** Smoothly limits peaks past [SOFT_CLIP_KNEE] so output never exceeds [-1, 1]. */
    fun softLimit(sample: Float): Float {
        if (!sample.isFinite()) return 0f
        val mag = abs(sample)
        if (mag <= SOFT_CLIP_KNEE) return sample
        val sign = if (sample < 0f) -1f else 1f
        val excess = (mag - SOFT_CLIP_KNEE) / (1.0f - SOFT_CLIP_KNEE)
        val limited = SOFT_CLIP_KNEE + (1.0f - SOFT_CLIP_KNEE) * tanh(excess.toDouble()).toFloat()
        return (sign * limited).coerceIn(-1.0f, 1.0f)
    }
}

/**
 * Stateful frame-by-frame whisper gain follower for real-time AudioRecord capture.
 * Uses smooth attack/release envelope tracking so gain transitions stay click-free.
 */
class WhisperGainProcessor(
    private val attackAlpha: Float = 0.35f,
    private val releaseAlpha: Float = 0.12f,
) {
    private var smoothedGain: Float = 1.0f

    fun reset() {
        smoothedGain = 1.0f
    }

    fun processFrame(frame: FloatArray, enabled: Boolean): FloatArray {
        if (!enabled || frame.isEmpty()) return frame
        val target = WhisperGain.computeGain(frame)
        val alpha = if (target < smoothedGain) attackAlpha else releaseAlpha
        smoothedGain += (target - smoothedGain) * alpha
        val gain = smoothedGain.coerceIn(1.0f, WhisperGain.MAX_GAIN)
        if (gain <= 1.001f) return frame
        return FloatArray(frame.size) { i -> WhisperGain.softLimit(frame[i] * gain) }
    }
}
