package com.waiwai.openramble.model

/**
 * Pure helper for #16 Instant Tap-Word Fix:
 * - computes exact ~0.6 s padded audio slice around a tapped [TimedWord]
 * - strips surrounding punctuation to extract clean `spoken` token
 * - saves `spoken -> written` to [WordBook] and updates both `take.words` and `take.text`.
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
        while (start < end && !token[start].isLetterOrDigit()) start++
        while (end > start && !token[end - 1].isLetterOrDigit()) end--
        return Triple(
            token.substring(0, start),
            token.substring(start, end),
            token.substring(end),
        )
    }

    fun applyFix(
        take: Take,
        wordIndex: Int,
        correctedWritten: String,
        wordBook: WordBook,
    ): Take {
        val target = take.words.getOrNull(wordIndex) ?: return take
        val cleanWritten = correctedWritten.trim()
        if (cleanWritten.isEmpty()) return take

        val (prefix, spokenCore, suffix) = splitPunctuation(target.text)
        val spokenKey = spokenCore.ifEmpty { target.text.trim() }
        val replacementToken = "$prefix$cleanWritten$suffix"

        if (spokenKey.isNotEmpty() && !spokenKey.equals(cleanWritten, ignoreCase = false)) {
            wordBook.add(spoken = spokenKey, written = cleanWritten)
        }

        val updatedWords = take.words.toMutableList()
        updatedWords[wordIndex] = target.copy(text = replacementToken)

        val updatedText = replaceNthWordOccurrence(
            text = take.text,
            oldToken = target.text,
            oldCore = spokenKey,
            newToken = replacementToken,
            newCore = cleanWritten,
            occurrenceHint = countPriorMatches(take.words, wordIndex, target.text, spokenKey),
        )
        val updatedRaw = take.rawVerbatimText?.let { raw ->
            replaceNthWordOccurrence(
                text = raw,
                oldToken = target.text,
                oldCore = spokenKey,
                newToken = replacementToken,
                newCore = cleanWritten,
                occurrenceHint = countPriorMatches(take.words, wordIndex, target.text, spokenKey),
            )
        }

        return take.copy(
            text = updatedText,
            rawVerbatimText = updatedRaw ?: updatedText,
            words = updatedWords,
        )
    }

    private fun countPriorMatches(
        words: List<TimedWord>,
        wordIndex: Int,
        exactToken: String,
        core: String,
    ): Int {
        var count = 0
        for (i in 0 until wordIndex) {
            val w = words[i].text
            if (w == exactToken || splitPunctuation(w).second.equals(core, ignoreCase = true)) {
                count++
            }
        }
        return count
    }

    private fun replaceNthWordOccurrence(
        text: String,
        oldToken: String,
        oldCore: String,
        newToken: String,
        newCore: String,
        occurrenceHint: Int,
    ): String {
        if (text.isEmpty() || oldCore.isEmpty()) return text
        // First try matching exact token with punctuation.
        val exactRegex = Regex(Regex.escape(oldToken))
        val exactMatches = exactRegex.findAll(text).toList()
        if (exactMatches.isNotEmpty()) {
            val picked = exactMatches.getOrNull(occurrenceHint) ?: exactMatches.first()
            return text.replaceRange(picked.range, newToken)
        }
        // Fallback: match core word case-insensitively on word boundaries.
        val coreRegex = Regex("""(?<!\p{L})${Regex.escape(oldCore)}(?!\p{L})""", RegexOption.IGNORE_CASE)
        val coreMatches = coreRegex.findAll(text).toList()
        if (coreMatches.isNotEmpty()) {
            val picked = coreMatches.getOrNull(occurrenceHint) ?: coreMatches.first()
            return text.replaceRange(picked.range, newCore)
        }
        return text
    }
}
