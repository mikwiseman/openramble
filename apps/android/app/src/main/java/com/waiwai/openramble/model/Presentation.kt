package com.waiwai.openramble.model

import java.util.Locale
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.roundToInt

/** How loud a stretch of sound is, on the scale every platform draws by. */
object Loudness {
    /** From here on somebody is speaking, and not only the room. */
    const val VOICE = 0.4f

    /** 0 is a quiet room, -50 dB, and 1 a voice close to the microphone, -15 dB. */
    fun of(rms: Double): Float = ((20 * log10(max(rms, 1e-9)) + 50) / 35).coerceIn(0.0, 1.0).toFloat()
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
    fun shownSeconds(seconds: Double): Int = max(0, seconds.roundToInt())

    fun duration(seconds: Double): String = duration(shownSeconds(seconds))

    fun duration(total: Int): String {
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
