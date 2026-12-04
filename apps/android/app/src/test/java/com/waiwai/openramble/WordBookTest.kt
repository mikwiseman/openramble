package com.waiwai.openramble

import com.waiwai.openramble.model.DictionaryReplacement
import com.waiwai.openramble.model.DictionarySyncLink
import com.waiwai.openramble.model.DictionaryTransfer
import com.waiwai.openramble.model.VoiceSnippet
import com.waiwai.openramble.model.WordBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Base64
import java.util.zip.Deflater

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
    fun syncLinkRoundTripsRawDeflateAndStandardZlib() {
        val words = listOf(DictionaryReplacement(spoken = "баушпиль", written = "Bauspiel"))
        val snippets = listOf(VoiceSnippet(trigger = "my email", expansion = "hi@example.com"))

        val link = DictionarySyncLink.encode(words, snippets)
        assertTrue(DictionarySyncLink.isDictionaryUrl(link))
        val decoded = DictionarySyncLink.decode(link)
        assertEquals("Bauspiel", decoded.replacements.single().written)
        assertEquals("hi@example.com", decoded.snippets.single().expansion)

        // Also verify RFC 1950 zlib stream (as produced by Python zlib.compress in openramble-personalize)
        val compact = DictionaryTransfer.export(words, snippets, compact = true).toByteArray(Charsets.UTF_8)
        val def = Deflater(Deflater.DEFAULT_COMPRESSION, false) // standard zlib header + Adler32
        def.setInput(compact)
        def.finish()
        val out = ByteArrayOutputStream()
        val buf = ByteArray(1024)
        while (!def.finished()) {
            val n = def.deflate(buf)
            if (n <= 0) break
            out.write(buf, 0, n)
        }
        def.end()
        val z = Base64.getUrlEncoder().withoutPadding().encodeToString(out.toByteArray())
        val pyLink = "openramble://dictionary?v=1&z=$z"
        val pyDecoded = DictionarySyncLink.decode(pyLink)
        assertEquals("Bauspiel", pyDecoded.replacements.single().written)
    }

    @Test
    fun wordBookPersistsAndMergesWithoutDuplicates() {
        val file = File(tmp.root, "words.json")
        val book = WordBook(file)
        assertTrue(book.add("open ramble", "OpenRamble"))
        assertTrue(book.addSnippet("my link", "https://waiwai.is/ramble"))

        val reloaded = WordBook(file)
        assertEquals(1, reloaded.entries.value.size)
        assertEquals(1, reloaded.snippets.value.size)

        val repeat = reloaded.mergeJson(book.exportJson())
        assertEquals(0, repeat.added)
        assertEquals(0, repeat.updated)
    }
}
