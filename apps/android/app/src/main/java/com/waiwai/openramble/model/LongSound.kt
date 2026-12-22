package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeLoudness
import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.Closeable
import kotlin.math.abs

/**
 * A recording that is written down straight from its file. Never more than [stretch] samples of it are in
 * memory, ten minutes, so it can be as long as it likes. One that is not longer is heard whole by Voice Lock.
 */
internal class LongSound(
    private val file: WavFile.Reader,
    private val stretch: Int = 10 * 60 * WavFile.SAMPLE_RATE,
) : Closeable by file {
    val samples: Int get() = file.samples

    /** One piece for the engine, cut at a pause: the samples [from] to [to] of the recording. */
    class Piece(
        val from: Int,
        val to: Int,
        val isAll: Boolean,
        val samples: FloatArray,
        /** The voice to follow, and how much of it there is every 80 ms, when it is followed. */
        val voice: FloatArray?,
        val voiceOverTime: FloatArray?,
    )

    /** What a dictation is raised by for the engine, see [com.waiwai.openramble.engine.NativeBridge.quietGain]. */
    suspend fun quietGain(): Float = listen(0) { it.quietGain() }

    /**
     * Whether nobody speaks from the sample [from] on. The engine can write words that nobody said into a long
     * silence, so it does not hear one. A whisper is louder than -54 dBFS.
     */
    suspend fun isSilentFrom(from: Int): Boolean = withContext(Dispatchers.IO) {
        var loudest = 0f
        file.forEachSecond(from) { second -> second.forEach { loudest = maxOf(loudest, abs(it)) } }
        loudest < SILENCE
    }

    private suspend fun <T> listen(from: Int, answer: (NativeLoudness) -> T): T = withContext(Dispatchers.IO) {
        NativeLoudness().use { loudness ->
            file.forEachSecond(from, loudness::add)
            answer(loudness)
        }
    }

    /**
     * Hands the recording from [from] on to [write], a piece at a time. [follow] looks for the voice in a longer
     * stretch than one piece, because it needs more to know it by.
     */
    suspend fun pieces(
        from: Int,
        follow: (suspend (FloatArray) -> Pair<FloatArray, FloatArray>?)?,
        write: suspend (Piece) -> Unit,
    ) {
        val ends = listen(from) { it.pieceEnds() }.map { from + it }.filter { it > from }
        var at = from
        var around = FloatArray(0)
        var aroundFrom = 0
        var voice: Pair<FloatArray, FloatArray>? = null
        for (end in ends) {
            if (follow != null && end > aroundFrom + around.size) {
                aroundFrom = if (samples <= stretch) 0 else at
                val to = if (samples <= stretch) samples else ends.last { it == end || it <= aroundFrom + stretch }
                around = read(aroundFrom, to)
                voice = follow(around)
            }
            write(
                Piece(
                    from = at,
                    to = end,
                    isAll = ends.size == 1,
                    samples = if (follow == null) read(at, end) else around.copyOfRange(at - aroundFrom, end - aroundFrom),
                    voice = voice?.first,
                    voiceOverTime = voice?.second?.let { steps(it, at - aroundFrom, end - aroundFrom) },
                ),
            )
            at = end
        }
    }

    private suspend fun read(from: Int, to: Int): FloatArray = withContext(Dispatchers.IO) { file.read(from, to) }

    /** The part of the four numbers for every 80 ms that belongs to the samples [from] to [to]. */
    private fun steps(all: FloatArray, from: Int, to: Int): FloatArray {
        val count = all.size / 4
        if (count == 0) return FloatArray(0)
        val first = (from / STEP).coerceIn(0, count - 1)
        val last = ((to + STEP - 1) / STEP).coerceIn(first + 1, count)
        return all.copyOfRange(first * 4, last * 4)
    }

    /**
     * Asks [follow] which of the [words] stay, a stretch at a time, and puts the answers together. A stretch in
     * which nothing stays leaves no words; only when that is so everywhere are they all kept for "Show text".
     */
    suspend fun follow(
        raw: String,
        words: List<NativeTimedWord>,
        follow: suspend (raw: String, words: List<NativeTimedWord>, samples: FloatArray) -> FollowedVoice,
    ): FollowedVoice {
        if (samples <= stretch) return follow(raw, words, read(0, samples))
        val parts = stretches(words).map { part ->
            val from = at(part.first().t0Ms - MARGIN_MS)
            val to = at(part.maxOf { it.t1Ms } + MARGIN_MS).coerceIn(from, minOf(samples.toLong(), from + stretch.toLong()).toInt())
            val offset = from * 1000L / WavFile.SAMPLE_RATE
            val heard = follow(
                part.joinToString(" ") { it.text.trim() },
                part.map { it.copy(t0Ms = it.t0Ms - offset, t1Ms = it.t1Ms - offset) },
                read(from, to),
            )
            heard.copy(words = heard.words.map { it.copy(t0Ms = it.t0Ms + offset, t1Ms = it.t1Ms + offset) })
        }
        val kept = parts.filterNot { it.suppressedAll }
        return when {
            parts.isEmpty() -> FollowedVoice(raw, words)
            kept.isEmpty() -> FollowedVoice(raw, words, suppressedAll = true)
            else -> FollowedVoice(
                text = kept.joinToString(" ") { it.text },
                words = kept.flatMap { it.words },
                partial = parts.any { it.suppressedAll || it.partial },
            )
        }
    }

    private fun at(ms: Long): Int = (ms.coerceAtLeast(0L) * WavFile.SAMPLE_RATE / 1000L).coerceAtMost(samples.toLong()).toInt()

    /** The words, in groups that were each said within one stretch. */
    private fun stretches(words: List<NativeTimedWord>): List<List<NativeTimedWord>> {
        val most = stretch * 1000L / WavFile.SAMPLE_RATE - 2 * MARGIN_MS
        val groups = mutableListOf<MutableList<NativeTimedWord>>()
        for (word in words) {
            val group = groups.lastOrNull()
            if (group == null || word.t1Ms - group.first().t0Ms > most) groups += mutableListOf(word) else group += word
        }
        return groups
    }

    private companion object {
        /** Samples in 80 ms. */
        const val STEP = 1280
        const val MARGIN_MS = 1_000L
        /** -54 dBFS: `DEFAULT_NEURAL_VAD_FLOOR` of the shared core. */
        const val SILENCE = 0.002f
    }
}
