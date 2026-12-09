package com.waiwai.openramble.model

import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The listening sign while you speak: five columns of red blocks, the newest
 * fifth of a second on the right. Silence stays one flat row; a raised voice
 * reaches the top; blocks hold briefly before falling so the sign stays calm.
 */
class Skyline(
    private val reduceMotion: Boolean = false,
    private val holdMs: Long = 180L,
    private val stepMs: Long = 250L,
) {
    private val _heights = IntArray(COLUMNS) { 1 }
    private val risenAtMs = LongArray(COLUMNS) { Long.MIN_VALUE / 2 }
    private var steppedAtMs: Long = Long.MIN_VALUE / 2

    val heights: List<Int>
        get() = _heights.toList()

    fun hear(levels: FloatArray, nowMs: Long): List<Int> {
        if (reduceMotion && nowMs - steppedAtMs < stepMs) {
            return heights
        }
        val target = targets(levels)
        var changed = false
        for (col in 0 until COLUMNS) {
            val t = target[col]
            if (t > _heights[col]) {
                _heights[col] = t
                risenAtMs[col] = nowMs
                changed = true
            } else if (t < _heights[col] && (reduceMotion || nowMs - risenAtMs[col] >= holdMs)) {
                _heights[col] = t
                changed = true
            }
        }
        if (changed) steppedAtMs = nowMs
        return heights
    }

    fun reset() {
        for (i in 0 until COLUMNS) {
            _heights[i] = 1
            risenAtMs[i] = Long.MIN_VALUE / 2
        }
        steppedAtMs = Long.MIN_VALUE / 2
    }

    companion object {
        const val COLUMNS = 5
        const val ROWS = 5
        const val WINDOW = 4

        fun targets(levels: FloatArray): IntArray {
            val out = IntArray(COLUMNS) { 1 }
            for (col in 0 until COLUMNS) {
                val end = levels.size - (COLUMNS - 1 - col) * WINDOW
                val start = max(0, end - WINDOW)
                if (end <= start) {
                    out[col] = 1
                    continue
                }
                var loudest = 0f
                for (i in start until min(end, levels.size)) {
                    if (levels[i] > loudest) loudest = levels[i]
                }
                val reach = (loudest.toDouble() - 0.16) / 0.58
                out[col] = 1 + min(ROWS - 1, max(0, (reach * (ROWS - 1)).roundToInt()))
            }
            return out
        }
    }
}

/**
 * Tracks model download pace, ETA, and network stalls over a 20-second window.
 */
class DownloadPace(
    private val stallAfterMs: Long = 10_000L,
    private val spanMs: Long = 20_000L,
) {
    private data class Sample(val timeMs: Long, val bytes: Long)

    private val samples = ArrayDeque<Sample>()
    private var changedAtMs: Long? = null

    fun note(received: Long, nowMs: Long) {
        if (samples.lastOrNull()?.bytes != received) {
            changedAtMs = nowMs
            samples.addLast(Sample(nowMs, received))
        }
        val newest = samples.lastOrNull()?.timeMs ?: return
        while (samples.size > 1 && nowMs - samples.first().timeMs > spanMs && samples.first().timeMs != newest) {
            samples.removeFirst()
        }
    }

    fun reset() {
        samples.clear()
        changedAtMs = null
    }

    fun isStalled(nowMs: Long): Boolean {
        val last = changedAtMs ?: return false
        return nowMs - last >= stallAfterMs
    }

    /** Whole minutes until the download is done, 0 for under a minute, null while the pace is unknown. */
    fun minutesLeft(total: Long, nowMs: Long): Int? {
        if (samples.size < 2) return null
        val first = samples.first()
        val last = samples.last()
        val elapsedSec = (last.timeMs - first.timeMs) / 1000.0
        if (elapsedSec < 3.0) return null
        val rate = (last.bytes - first.bytes).toDouble() / elapsedSec
        if (rate <= 0.0) return null
        val remainingSec = max(0L, total - last.bytes).toDouble() / rate
        if (remainingSec < 60.0) return 0
        return (remainingSec / 60.0).roundToInt()
    }

    companion object {
        /** A size in whole megabytes, as it is shown. */
        fun megabytes(bytes: Long): Int = (bytes.toDouble() / 1_000_000.0).roundToInt()

        /** Megabytes received so far, rounded down so the count never runs ahead of the download. */
        fun megabytesReceived(received: Long): Int = (received / 1_000_000L).toInt()
    }
}

object TimeFormatting {
    fun duration(seconds: Double): String {
        val total = max(0, seconds.roundToInt())
        val h = total / 3600
        val m = (total % 3600) / 60
        val s = total % 60
        return if (h > 0) {
            String.format(Locale.ROOT, "%d:%02d:%02d", h, m, s)
        } else {
            String.format(Locale.ROOT, "%d:%02d", m, s)
        }
    }
}

/** Which way a piece of the person's own text runs. */
object TextFlow {
    /** True when the first letter of [text] belongs to a right-to-left script (Hebrew, Arabic). */
    fun isRightToLeft(text: String): Boolean {
        var index = 0
        while (index < text.length) {
            val point = text.codePointAt(index)
            when (Character.getDirectionality(point)) {
                Character.DIRECTIONALITY_LEFT_TO_RIGHT -> return false
                Character.DIRECTIONALITY_RIGHT_TO_LEFT,
                Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC,
                -> return true
            }
            index += Character.charCount(point)
        }
        return false
    }
}
