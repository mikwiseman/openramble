package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.system.WavFile

/** One stretch of a take's sound, in samples, and the words heard in it. */
internal data class VoicePart(val from: Int, val to: Int, val words: IntRange) {
    companion object {
        private fun sample(ms: Long): Long = ms * WavFile.SAMPLE_RATE / 1000L

        /** The whole take when it is at most [limit] samples long, else about equal parts that cut no word in two. */
        fun of(words: List<NativeTimedWord>, total: Int, limit: Int): List<VoicePart> {
            val count = if (total <= limit) 1 else ((total.toLong() + limit - 1) / limit).toInt()
            val parts = mutableListOf<VoicePart>()
            var from = 0
            var word = 0
            for (number in 1..count) {
                var to = (total.toLong() * number / count).toInt()
                var next = word
                while (next < words.size && (number == count || sample(words[next].t0Ms) < to)) next++
                if (next > word) to = maxOf(to.toLong(), sample(words[next - 1].t1Ms)).coerceAtMost(total.toLong()).toInt()
                if (to > from) {
                    parts += VoicePart(from, to, word until next)
                    from = to
                    word = next
                }
            }
            return parts
        }
    }
}

/** What Voice Lock leaves of a take. With [suppressedAll] the words are all here, for "Show it anyway". */
internal data class FollowedVoice(
    val text: String,
    val words: List<NativeTimedWord>,
    val suppressedAll: Boolean = false,
    val partial: Boolean = false,
) {
    companion object {
        /** With [requiresMatch] a stretch counts as the person's own only when the voice was matched. */
        fun of(
            raw: String,
            words: List<NativeTimedWord>,
            results: List<Pair<VoicePart, VoiceLockWordFilterResult>>,
            requiresMatch: Boolean,
        ): FollowedVoice {
            fun passes(result: VoiceLockWordFilterResult) = result is VoiceLockWordFilterResult.PassThrough &&
                (!requiresMatch || result.reason == VoiceLockKeepReason.SPEAKER_MATCHED)

            if (results.all { (_, result) -> passes(result) }) return FollowedVoice(raw, words)
            val kept = results.flatMap { (part, result) ->
                when {
                    passes(result) -> part.words.toList()
                    result is VoiceLockWordFilterResult.KeepSubset ->
                        result.keptIndices.map { part.words.first + it }.filter { it in part.words }
                    else -> emptyList()
                }
            }.mapNotNull { words.getOrNull(it) }
            val text = kept.map { it.text.trim() }.filter { it.isNotEmpty() }.joinToString(" ")
            return if (text.isEmpty()) {
                FollowedVoice(raw, words, suppressedAll = true)
            } else {
                FollowedVoice(text, kept, partial = kept.size < words.size)
            }
        }
    }
}
