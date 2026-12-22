package com.waiwai.openramble.model

import com.waiwai.openramble.system.WavFile
import kotlin.math.abs

/**
 * What is being said, handed on a phrase at a time. [cutAfter] hears how loud a frame is and how long, and
 * answers after how many of the waiting samples a phrase ended, if one did.
 *
 * In a room that is never quiet no phrase ends. One that grows over [longest] is given up, with everything
 * after it: the engine takes no more at once, and the recording is cut at its quietest moments when it is over.
 */
internal class PhraseBuffer(
    private val longest: Int = LONGEST,
    private val cutAfter: (peak: Float, count: Int) -> Int?,
) {
    private var waiting = FloatArray(minOf(longest, 20 * WavFile.SAMPLE_RATE))
    private var length = 0

    var isGivenUp = false
        private set

    /** The phrase that ended with [frame], or null while it goes on. */
    fun add(frame: FloatArray): FloatArray? {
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
        val cut = cutAfter(frame.maxOf { abs(it) }, frame.size)?.takeIf { it in 1..length } ?: return null
        val phrase = waiting.copyOf(cut)
        waiting.copyInto(waiting, 0, cut, length)
        length -= cut
        return phrase
    }

    companion object {
        /** Two minutes. */
        const val LONGEST = 120 * WavFile.SAMPLE_RATE
    }
}
