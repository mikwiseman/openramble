package com.waiwai.openramble.model

import java.util.Locale

/** A word of a text as it is read, and where it stands in the text. */
data class ShownWord(val text: String, val start: Int, val end: Int) {
    companion object {
        fun of(text: String): List<ShownWord> = buildList {
            var at = 0
            while (at < text.length) {
                if (text[at].isWhitespace()) {
                    at++
                    continue
                }
                val start = at
                while (at < text.length && !text[at].isWhitespace()) at++
                add(ShownWord(text.substring(start, at), start, at))
            }
        }

        /** The word at a place in the text, or null between two paragraphs. */
        fun at(words: List<ShownWord>, offset: Int): Int? {
            val found = words.binarySearch { if (it.end < offset) -1 else if (it.start > offset) 1 else 0 }
            return found.takeIf { it >= 0 }
        }
    }
}

/** The words of a take as they are read, and when each was said. */
class Reading(take: Take) {
    val words: List<ShownWord> = ShownWord.of(take.text)
    val timeline: WordTimeline? = WordTimeline.of(words.map { it.text }, take.words)
}

/**
 * When each word a take shows was spoken.
 *
 * The words a person reads are not the words the engine heard: hesitations are gone, a spoken address is one
 * word, and the person may have corrected some. So the shown words are matched to the heard ones in order,
 * each to the nearest one that reads the same, and a word with no match takes its time from its neighbours.
 * When too little matches there is no timeline. A port of `WordTimeline` in the iPhone app.
 */
class WordTimeline private constructor(
    /** When each shown word begins and ends, in seconds. Neither ever runs backwards. */
    val starts: List<Double>,
    val ends: List<Double>,
    /** The heard word each shown one came from. */
    val heard: List<Int?>,
) {
    /** How many of the shown words have begun by [time]. */
    fun spokenBy(time: Double): Int {
        var low = 0
        var high = starts.size
        while (low < high) {
            val middle = (low + high) / 2
            if (starts[middle] <= time) low = middle + 1 else high = middle
        }
        return low
    }

    /** What a reader sees at [time]. It changes with the words, and not with every step of the sound. */
    fun at(time: Double): Heard {
        val spoken = spokenBy(time)
        return Heard(spoken, marked = (spoken - 1).takeIf { it >= 0 && time <= ends[it] + 0.15 })
    }

    /** How many words have been said, and the one that is being said. */
    data class Heard(val spoken: Int, val marked: Int?)

    companion object {
        /** How far ahead a shown word may look for the heard word it came from. */
        private const val REACH = 12

        /** At least this share of the shown words must be found among the heard. */
        private const val LEAST_MATCHED = 0.5

        fun of(shown: List<String>, heard: List<TimedWord>): WordTimeline? {
            if (shown.isEmpty() || heard.isEmpty()) return null
            val heardKeys = heard.map { key(it.text) }
            val from = arrayOfNulls<Int>(shown.size)
            var next = 0
            var readable = 0
            var matched = 0
            shown.forEachIndexed { index, word ->
                val key = key(word)
                if (key.isEmpty()) return@forEachIndexed
                readable++
                val found = (next until minOf(heard.size, next + REACH)).firstOrNull { heardKeys[it] == key }
                    ?: return@forEachIndexed
                from[index] = found
                next = found + 1
                matched++
            }
            if (readable == 0 || matched < readable * LEAST_MATCHED) return null
            val last = heard.last().endSec
            val starts = filled(from.map { it?.let { at -> heard[at].startSec } }, last)
            val ends = starts.mapIndexed { index, start ->
                maxOf(start, from[index]?.let { heard[it].endSec } ?: starts.getOrElse(index + 1) { last })
            }
            return WordTimeline(starts, ends, from.toList())
        }

        /** Letters and digits only, in lower case: "Years." and "years" are one word. */
        private fun key(word: String): String = word.lowercase(Locale.ROOT).filter(TapWordFixer::isWordPart)

        /** Gives every word without a time one between its neighbours', evenly. */
        private fun filled(times: List<Double?>, end: Double): List<Double> {
            val result = ArrayList<Double>(times.size)
            var previous = 0.0
            while (result.size < times.size) {
                val index = result.size
                times[index]?.let {
                    previous = maxOf(previous, it)
                    result += previous
                }
                if (result.size > index) continue
                var after = index
                while (after < times.size && times[after] == null) after++
                val next = maxOf(previous, times.getOrNull(after) ?: end)
                val steps = after - index + 1
                for (gap in 1 until steps) result += previous + (next - previous) * gap / steps
            }
            return result
        }
    }
}
