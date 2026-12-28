package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.RecognizeResult

/**
 * The pauses of one recording in which a person only thinks. The engine puts a full stop there, in the middle of a
 * sentence. When it hears the same words with a shorter pause it does not, so those are heard a second time, and of
 * that only the mark is taken. The words stay as they are.
 */
internal interface ThinkingPauses : AutoCloseable {
    /**
     * [samples] are a piece of the recording that begins at the sample [base], and [words] what the engine heard in
     * it. [isKept] is false for a piece that may still grow.
     */
    fun hear(words: List<NativeTimedWord>, samples: FloatArray, base: Int, isKept: Boolean)

    /** What is to be heard next, if anything is. It stays the next until [heard]. */
    fun next(): FloatArray?

    /** The engine wrote [words] for [next], or could not. */
    fun heard(words: List<NativeTimedWord>?)

    /** The whole recording without the wrong full stops, or nothing when it stays as it is. */
    fun settled(text: String, words: List<NativeTimedWord>): Pair<String, List<NativeTimedWord>>?
}

/** Hears what waits, one after the other, as long as it [goesOn]. What is called off is still there afterwards. */
internal suspend fun ThinkingPauses.listen(
    goesOn: () -> Boolean,
    recognize: suspend (FloatArray) -> RecognizeResult?,
) {
    while (goesOn()) {
        val result = recognize(next() ?: return)?.takeIf { it.status == "ok" }
        if (result == null && !goesOn()) return
        heard(result?.words)
    }
}
