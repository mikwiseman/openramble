package com.waiwai.openramble.model

import java.util.Locale
import kotlin.math.abs

/**
 * Pure helper for #16 Instant Tap-Word Fix:
 * - computes exact ~0.6 s padded audio slice around a tapped [TimedWord]
 * - strips surrounding punctuation to extract clean `spoken` token
 * - rewrites the tapped word, and only it, in `take.words` and `take.text`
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

    /** With [always] the word is also written this way in every later take. */
    fun applyFix(
        take: Take,
        wordIndex: Int,
        correctedWritten: String,
        wordBook: WordBook,
        always: Boolean,
    ): Take {
        val target = take.words.getOrNull(wordIndex) ?: return take
        val cleanWritten = correctedWritten.trim()
        if (cleanWritten.isEmpty()) return take

        val (prefix, spokenCore, suffix) = splitPunctuation(target.text)
        val spokenKey = spokenCore.ifEmpty { target.text.trim() }
        val replacementToken = "$prefix$cleanWritten$suffix"

        if (always && spokenKey.isNotEmpty() && !spokenKey.equals(cleanWritten, ignoreCase = false)) {
            wordBook.add(spoken = spokenKey, written = cleanWritten)
        }

        val updatedWords = take.words.toMutableList()
        updatedWords[wordIndex] = target.copy(text = replacementToken)

        val updatedText = rewriteTapped(take.text, take.words, wordIndex, spokenKey, cleanWritten)
        val updatedRaw = take.rawVerbatimText?.let { rewriteTapped(it, take.words, wordIndex, spokenKey, cleanWritten) }

        return take.copy(
            text = updatedText,
            rawVerbatimText = updatedRaw ?: updatedText,
            words = updatedWords,
        )
    }

    private class Token(val start: Int, val core: String)

    /**
     * Rewrites in [text] the one word heard at [wordIndex]. The text was cleaned up after the words were
     * heard, so the same word can stand in it fewer times: its neighbours then say which one was tapped.
     */
    private fun rewriteTapped(
        text: String,
        words: List<TimedWord>,
        wordIndex: Int,
        heard: String,
        written: String,
    ): String {
        val target = heard.lowercase(Locale.ROOT)
        if (target.isEmpty()) return text
        val tokens = Regex("""\S+""").findAll(text).map { match ->
            val (prefix, core, _) = splitPunctuation(match.value)
            Token(match.range.first + prefix.length, core.ifEmpty { match.value })
        }.toList()
        val inText = tokens.map { it.core.lowercase(Locale.ROOT) }
        val inWords = words.map { w -> splitPunctuation(w.text).second.ifEmpty { w.text.trim() }.lowercase(Locale.ROOT) }

        val candidates = inText.indices.filter { inText[it] == target }
        if (candidates.isEmpty()) return rewriteInsideToken(text, heard, written)
        val sameWords = inWords.indices.filter { inWords[it] == target }
        val picked = if (candidates.size == sameWords.size) {
            candidates[sameWords.indexOf(wordIndex)]
        } else {
            candidates.minWith(
                compareByDescending<Int> { sharedNeighbours(inText, it, inWords, wordIndex) }
                    .thenBy { abs(it.toDouble() / inText.size - wordIndex.toDouble() / inWords.size) },
            )
        }
        val token = tokens[picked]
        // A word the cleanup began a sentence with keeps its capital.
        val capital = token.core.first().isUpperCase() && heard.first().isLowerCase()
        val put = if (capital) written.replaceFirstChar { it.uppercaseChar() } else written
        return text.replaceRange(token.start, token.start + token.core.length, put)
    }

    /** How many of the four words before and the four after stand beside both places. */
    private fun sharedNeighbours(text: List<String>, textAt: Int, words: List<String>, wordAt: Int): Int {
        fun near(list: List<String>, at: Int, step: Int) = (1..4).mapNotNull { list.getOrNull(at + it * step) }.toSet()
        return listOf(-1, 1).sumOf { step -> (near(text, textAt, step) intersect near(words, wordAt, step)).size }
    }

    /** A word glued to another by a dash or a slash, when there is no doubt which one it is. */
    private fun rewriteInsideToken(text: String, heard: String, written: String): String {
        val whole = Regex(
            """(?<![\p{L}\p{M}\p{N}])${Regex.escape(heard)}(?![\p{L}\p{M}\p{N}])""",
            RegexOption.IGNORE_CASE,
        )
        val match = whole.findAll(text).toList().singleOrNull() ?: return text
        return text.replaceRange(match.range, written)
    }

    private fun isWordPart(char: Char): Boolean = char.isLetterOrDigit() || when (char.category) {
        CharCategory.NON_SPACING_MARK, CharCategory.COMBINING_SPACING_MARK, CharCategory.ENCLOSING_MARK -> true
        else -> false
    }
}
