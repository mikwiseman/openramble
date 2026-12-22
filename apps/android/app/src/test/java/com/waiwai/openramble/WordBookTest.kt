package com.waiwai.openramble

import com.waiwai.openramble.model.DictionaryReplacement
import com.waiwai.openramble.model.DictionaryTransfer
import com.waiwai.openramble.model.VoiceSnippet
import com.waiwai.openramble.model.WordBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class WordBookTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @Test
    fun dictionaryTransferRoundTripsAndOmitsDefaults() {
        val words = listOf(
            DictionaryReplacement(spoken = "open ramble", written = "OpenRamble"),
            DictionaryReplacement(
                spoken = "сентри",
                written = "Sentry",
                inflects = false,
                noAcousticBoost = true,
                allowsPhoneticMatching = false,
            ),
        )
        val snippets = listOf(
            VoiceSnippet(trigger = "my site", expansion = "https://waiwai.is/ramble"),
        )
        val exported = DictionaryTransfer.export(words, snippets)
        assertTrue(exported.contains("\"openRambleDictionary\": 1"))

        val parsed = DictionaryTransfer.readBundle(exported)
        assertEquals(2, parsed.replacements.size)
        assertEquals("OpenRamble", parsed.replacements[0].written)
        assertTrue(parsed.replacements[0].inflects)
        assertEquals(false, parsed.replacements[1].inflects)
        assertEquals(true, parsed.replacements[1].noAcousticBoost)
        assertEquals(1, parsed.snippets.size)
        assertEquals("https://waiwai.is/ramble", parsed.snippets[0].expansion)
    }

    @Test
    fun wordBookIsStillThereAfterARestart() {
        val file = File(tmp.root, "words.json")
        val book = WordBook(file)
        assertTrue(book.add("open ramble", "OpenRamble"))
        assertTrue(book.addSnippet("my link", "https://waiwai.is/ramble"))

        val reloaded = WordBook(file)
        assertEquals(1, reloaded.entries.value.size)
        assertEquals(1, reloaded.snippets.value.size)
    }
}
