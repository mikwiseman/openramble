package com.waiwai.openramble.model

/**
 * Pure helper for #16 Instant Tap-Word Fix:
 * - computes exact ~0.6 s padded audio slice around a tapped word
 * - strips surrounding punctuation to extract clean `spoken` token
 * - rewrites the tapped word, and only it, in `take.text` and `take.words`
 * - saves `spoken -> written` to [WordBook] when the person wants it always written this way.
 */
object TapWordFixer {
    const val DEFAULT_PAD_SEC: Double = 0.30

    fun computeSliceWindow(
        word: TimedWord,
        totalDurationSec: Double,
        padSec: Double = DEFAULT_PAD_SEC,
    ): Pair<Double, Double> {
        val maxEnd = maxOf(totalDurationSec, word.endSec).coerceAtLeast(0.0)
        val start = (word.startSec - padSec).coerceAtLeast(0.0)
        val end = (word.endSec + padSec).coerceAtMost(maxEnd)
        return start to maxOf(start, end)
    }

    /** Strips leading/trailing punctuation, returning `(prefix, coreWord, suffix)`. */
    fun splitPunctuation(token: String): Triple<String, String, String> {
        var start = 0
        var end = token.length
        while (start < end && !isWordPart(token[start])) start++
        while (end > start && !isWordPart(token[end - 1])) end--
        return Triple(
            token.substring(0, start),
            token.substring(start, end),
            token.substring(end),
        )
    }

    /**
     * Rewrites the word at [index] of the text as it is read, and only it. With [always] the word is also
     * written this way in every later take.
     */
    fun applyFix(take: Take, index: Int, correctedWritten: String, wordBook: WordBook, always: Boolean): Take {
        val shown = ShownWord.of(take.text)
        val target = shown.getOrNull(index) ?: return take
        val written = correctedWritten.trim()
        if (written.isEmpty()) return take

        val (prefix, core, suffix) = splitPunctuation(target.text)
        val spoken = core.ifEmpty { target.text }
        if (always && spoken != written) wordBook.add(spoken = spoken, written = written)

        val put = if (core.isEmpty()) written else "$prefix$written$suffix"
        // The word that was heard changes with it, so that a tap still finds its sound.
        val heard = WordTimeline.of(shown.map { it.text }, take.words)?.heard?.get(index)
        return take.withText(take.text.replaceRange(target.start, target.end, put)).copy(
            words = take.words.mapIndexed { at, word -> if (at == heard) word.copy(text = put) else word },
        )
    }

    internal fun isWordPart(char: Char): Boolean = char.isLetterOrDigit() || when (char.category) {
        CharCategory.NON_SPACING_MARK, CharCategory.COMBINING_SPACING_MARK, CharCategory.ENCLOSING_MARK -> true
        else -> false
    }
}
