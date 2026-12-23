package com.waiwai.openramble.model

import com.waiwai.openramble.engine.Decision
import com.waiwai.openramble.engine.Pause
import com.waiwai.openramble.system.WavFile
import kotlin.math.abs

/** What a [pause] means, and the sound it is about, as a copy. */
internal class Waited(val pause: Pause, val samples: FloatArray)

/**
 * What is being said, handed on a phrase at a time, and at a pause also what waits for its phrase. [decide] hears how
 * loud a frame is and how long.
 *
 * In a room that is never quiet no phrase ends. One that grows over [longest] is given up, with everything
 * after it: the engine takes no more at once, and the recording is cut at its quietest moments when it is over.
 */
internal class PhraseBuffer(
    private val longest: Int = LONGEST,
    private val decide: (peak: Float, count: Int) -> Decision?,
) {
    private var waiting = FloatArray(minOf(longest, 20 * WavFile.SAMPLE_RATE))
    private var length = 0

    var isGivenUp = false
        private set

    /** What [frame] decides, or null when it is only more of the same. */
    fun add(frame: FloatArray): Waited? {
        if (isGivenUp || frame.isEmpty()) return null
        val needed = length + frame.size
        if (needed > longest) {
            isGivenUp = true
            waiting = FloatArray(0)
            return null
        }
        if (needed > waiting.size) waiting = waiting.copyOf(maxOf(needed, waiting.size * 2))
        frame.copyInto(waiting, length)
        length = needed
        val decision = decide(frame.maxOf { abs(it) }, frame.size)?.takeIf { it.samples in 0..length } ?: return null
        val samples = waiting.copyOf(decision.samples)
        if (decision.pause == Pause.PHRASE_ENDS) {
            waiting.copyInto(waiting, 0, decision.samples, length)
            length -= decision.samples
        }
        return Waited(decision.pause, samples)
    }

    companion object {
        /** Two minutes. */
        const val LONGEST = 120 * WavFile.SAMPLE_RATE
    }
}
