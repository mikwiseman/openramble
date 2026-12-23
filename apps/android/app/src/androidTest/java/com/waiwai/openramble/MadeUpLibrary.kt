package com.waiwai.openramble

import com.waiwai.openramble.model.MomentFlag
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TimedWord
import kotlin.random.Random

/** Years of made-up dictations: nobody said a word of them. The same ones every time. */
object MadeUpLibrary {
    /** How every made-up take begins. */
    const val IDS = "00000000-0000-4000-8000-"
    const val LONG_TAKE = "${IDS}000000000000"

    /** How the hour of speech begins, which is the first of the list. */
    const val FIRST_WORDS = "Nobody ever said this hour."
    private const val NEWEST_MS = 1_790_000_000_000L
    private const val WORDS_A_SECOND = 2.5

    private val vocabulary = (
        "the of and to in is that it was for on with as at by this we have from or one had not but what all were when " +
            "there can an your which their said if do will each about how up out them then she many some so these would " +
            "other into has more her two like him see time could no make than first been its who now people my made over " +
            "did down only way find use may water long little very after words called just where most know meeting plan " +
            "garden kitchen window letter number station morning evening winter summer river mountain question answer"
        ).split(' ')

    /** [dictations] short ones and [recordings] of some minutes, newest first, and an hour of speech above them all. */
    fun takes(dictations: Int = 3_000, recordings: Int = 50, hourLong: Boolean = true): List<Take> {
        val random = Random(7)
        val short = List(dictations) { index ->
            take(id(index + 1), NEWEST_MS - index * 7_200_000L, 8 + random.nextInt(64), random, flagged = index % 40 == 0)
        }
        val long = List(recordings) { index ->
            take(id(1_000_000 + index), NEWEST_MS - index * 400_000_000L - 1, 500 + random.nextInt(600), random, flagged = false)
        }
        val hour = if (hourLong) listOf(take(LONG_TAKE, NEWEST_MS + 1, 9_000, random, flagged = true, begin = FIRST_WORDS)) else emptyList()
        return (short + long + hour).sortedByDescending { it.createdAtMs }
    }

    private fun id(number: Int) = IDS + "%012d".format(java.util.Locale.ROOT, number)

    private fun take(id: String, at: Long, count: Int, random: Random, flagged: Boolean, begin: String = ""): Take {
        val spoken = ArrayList<TimedWord>(count)
        val text = StringBuilder(begin)
        begin.split(' ').filter { it.isNotEmpty() }.forEach { spoken += TimedWord(it, spoken.size / WORDS_A_SECOND, (spoken.size + 0.8) / WORDS_A_SECOND) }
        var begins = true
        for (index in spoken.size until count) {
            val word = vocabulary[random.nextInt(vocabulary.size)]
            val ends = index == count - 1 || random.nextInt(12) == 0
            if (text.isNotEmpty()) text.append(if (begins && random.nextInt(8) == 0) "\n\n" else " ")
            val shown = (if (begins) word.replaceFirstChar(Char::uppercase) else word) + if (ends) "." else ""
            text.append(shown)
            begins = ends
            spoken += TimedWord(shown, index / WORDS_A_SECOND, (index + 0.8) / WORDS_A_SECOND)
        }
        return Take(
            id = id,
            createdAtMs = at,
            durationSec = count / WORDS_A_SECOND,
            text = text.toString(),
            rawVerbatimText = text.toString(),
            words = spoken,
            state = TakeState.WRITTEN,
            flags = if (flagged) listOf(MomentFlag(id = "flag-$id", offsetMs = 1_000L, createdAtMs = at)) else emptyList(),
        )
    }
}
