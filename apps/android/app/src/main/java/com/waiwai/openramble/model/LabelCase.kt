package com.waiwai.openramble.model

import java.util.Locale

/**
 * How the app's own short labels are written: lowercase, in the label face.
 * The strings themselves are kept in ordinary sentence case, the way a
 * translator writes them, and are lowered here when they are drawn.
 *
 * Names keep their capitals: a word with a capital inside it (OpenRamble,
 * iPhone, JSON) and the few plain names listed here. The rule is the Mac
 * app's `LabelCase.swift`.
 */
object LabelCase {
    /** Names spelled like ordinary words. */
    private val names = setOf("Android", "Mac", "English", "Russian")

    /** Names of two words, each spelled like an ordinary word. */
    private val phrases = listOf("OpenRamble Voice", "Clean Verbatim")

    fun text(label: String, locale: Locale): String {
        // A two-word name stands in as a mark no word contains, and comes back
        // as it was spelled.
        var marked = label
        val kept = mutableListOf<String>()
        for (phrase in phrases) {
            if (marked.contains(phrase)) {
                marked = marked.replace(phrase, "\uE000${kept.size}\uE001")
                kept += phrase
            }
        }

        val result = StringBuilder(marked.length)
        val word = StringBuilder()
        fun flush() {
            if (word.isEmpty()) return
            val spelled = word.toString()
            result.append(if (keepsCapitals(spelled)) spelled else spelled.lowercase(locale))
            word.setLength(0)
        }
        for (character in marked) {
            if (character.isLetterOrDigit()) {
                word.append(character)
            } else {
                flush()
                result.append(character)
            }
        }
        flush()

        var text = result.toString()
        kept.forEachIndexed { index, phrase -> text = text.replace("\uE000$index\uE001", phrase) }
        return text
    }

    private fun keepsCapitals(word: String): Boolean =
        word in names || word.drop(1).any { it.isUpperCase() }
}
