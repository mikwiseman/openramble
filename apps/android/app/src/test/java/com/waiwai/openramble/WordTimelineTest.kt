package com.waiwai.openramble

import com.waiwai.openramble.model.ShownWord
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TapWordFixer
import com.waiwai.openramble.model.TimedWord
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.model.WordTimeline
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** The same cases as the iPhone's WordTimelineTests, and the fix of a word on the page. */
class WordTimelineTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun heard(text: String, step: Double = 0.5) =
        text.split(" ").mapIndexed { i, word -> TimedWord(word, i * step, i * step + 0.4) }

    private fun timeline(shown: String, heard: List<TimedWord>) = WordTimeline.of(ShownWord.of(shown).map { it.text }, heard)

    private fun starts(shown: String, said: String, step: Double = 0.5) = timeline(shown, heard(said, step))!!.starts

    @Test
    fun wordsTakeTheTimeTheyWereSpoken() {
        assertEquals(listOf(0.0, 0.5, 1.0), starts("Hello there, world.", "hello there world"))
        assertEquals(
            "removed hesitations",
            listOf(0.5, 1.0, 1.5, 2.5, 3.0, 3.5),
            starts("So this is the first take.", "um so this is uh the first take"),
        )
        assertEquals(listOf(0.5, 1.0, 2.0, 2.5), starts("Привет, это первый дубль.", "ну привет это эээ первый дубль"))
    }

    @Test
    fun aWordWithoutAMatchStandsBetweenItsNeighbours() {
        assertEquals(
            listOf(0.0, 0.5, 2.0, 3.5),
            starts("Write to mik@example.com today.", "write to mik at example dot com today"),
        )
        assertEquals(1.5, starts("We deploy with Sentry on Monday.", "we deploy with century on monday")[3], 1e-9)
        val around = starts("Note: ship it on Friday, okay? Thanks.", "ship it on friday okay", step = 1.0)
        assertEquals(listOf(0.0, 0.0), around.take(2))
        assertEquals(4.0, around[5], 1e-9)
        assertTrue(around[6] > 4.0 && around[6] < 4.4)
    }

    @Test
    fun aRewrittenTextHasNoTimeline() {
        assertNull(timeline("Something else entirely was typed here instead.", heard("we deploy with sentry on monday")))
        assertNull(timeline("", heard("hello")))
        assertNull(timeline("Hello", emptyList()))
    }

    @Test
    fun theNumberOfWordsSpokenByATime() {
        val line = timeline("one two three four", heard("one two three four", step = 1.0))!!
        assertEquals(listOf(0, 1, 1, 3, 4), listOf(-1.0, 0.0, 0.99, 2.0, 60.0).map(line::spokenBy))
    }

    @Test
    fun aTapFindsItsWord() {
        val words = ShownWord.of("First line.\n\nSecond one.")
        assertEquals(listOf("First", "line.", "Second", "one."), words.map { it.text })
        assertEquals(0, ShownWord.at(words, 0))
        assertEquals("behind the last word of a line", 1, ShownWord.at(words, 11))
        assertNull("the air between paragraphs", ShownWord.at(words, 12))
        assertEquals(2, ShownWord.at(words, 13))
        assertNull(ShownWord.at(emptyList(), 0))
    }

    @Test
    fun aFixIsMadeWhereTheWordIsRead() {
        val take = Take(
            text = "So ask Mikel. Then ask Mikel again.",
            words = heard("um so ask mikel then uh ask mikel again"),
            state = TakeState.WRITTEN,
        )
        val book = WordBook(File(tmp.root, "words.json"))
        val fixed = TapWordFixer.applyFix(take, 5, " Mikkel ", book, always = true)
        assertEquals("So ask Mikel. Then ask Mikkel again.", fixed.text)
        assertEquals(fixed.text, fixed.cleanVerbatimText())
        assertEquals("the word that was heard there", "Mikkel", fixed.words[7].text)
        assertEquals("mikel", fixed.words[3].text)
        assertEquals("Mikel" to "Mikkel", book.entries.value.single().let { it.spoken to it.written })
        assertEquals("nothing typed", fixed, TapWordFixer.applyFix(fixed, 5, " ", book, always = false))
    }
}
