package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeTimedWord

/** What Voice Lock leaves of a take. With [suppressedAll] the words are all here, for "Show text". */
internal data class FollowedVoice(
    val text: String,
    val words: List<NativeTimedWord>,
    val suppressedAll: Boolean = false,
    val partial: Boolean = false,
) {
    companion object {
        /** With [requiresMatch] words count as the person's own only when the voice was matched. */
        fun of(
            raw: String,
            words: List<NativeTimedWord>,
            result: VoiceLockWordFilterResult,
            requiresMatch: Boolean,
        ): FollowedVoice {
            if (result is VoiceLockWordFilterResult.PassThrough &&
                (!requiresMatch || result.reason == VoiceLockKeepReason.SPEAKER_MATCHED)
            ) {
                return FollowedVoice(raw, words)
            }
            val kept = (result as? VoiceLockWordFilterResult.KeepSubset)?.keptIndices.orEmpty()
                .mapNotNull { words.getOrNull(it) }
            val text = kept.map { it.text.trim() }.filter { it.isNotEmpty() }.joinToString(" ")
            return if (text.isEmpty()) {
                FollowedVoice(raw, words, suppressedAll = true)
            } else {
                FollowedVoice(text, kept, partial = kept.size < words.size)
            }
        }
    }
}
