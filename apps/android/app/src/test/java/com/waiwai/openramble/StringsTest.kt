package com.waiwai.openramble

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * The app's words, read from the resource files themselves: every language
 * says the same things as English, with the same blanks to fill, and names no
 * spoken phrase the text pipeline does not act on.
 */
class StringsTest {
    private class Strings(val strings: Map<String, String>, val plurals: Map<String, Map<String, String>>)

    private val resources = File("src/main/res")

    private fun read(file: File): Strings {
        val root = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).documentElement
        val strings = LinkedHashMap<String, String>()
        val plurals = LinkedHashMap<String, Map<String, String>>()
        val nodes = root.childNodes
        for (index in 0 until nodes.length) {
            val element = nodes.item(index) as? Element ?: continue
            val name = element.getAttribute("name")
            when (element.tagName) {
                "string" -> if (element.getAttribute("translatable") != "false") strings[name] = element.textContent
                "plurals" -> {
                    val forms = LinkedHashMap<String, String>()
                    val items = element.getElementsByTagName("item")
                    for (item in 0 until items.length) {
                        val form = items.item(item) as Element
                        forms[form.getAttribute("quantity")] = form.textContent
                    }
                    plurals[name] = forms
                }
            }
        }
        return Strings(strings, plurals)
    }

    private val english = read(File(resources, "values/strings.xml"))

    /** Every translation that exists, by its folder name: "values-ru", later "values-de", "values-iw". */
    private val translations: Map<String, Strings> =
        resources.listFiles { dir -> dir.isDirectory && dir.name.startsWith("values-") }.orEmpty()
            .map { File(it, "strings.xml") }
            .filter { it.exists() }
            .associate { it.parentFile.name to read(it) }

    private fun blanks(text: String): List<String> =
        Regex("""%(\d+\$)?[sd]""").findAll(text).map { it.value }.sorted().toList()

    @Test
    fun russianIsThere() {
        assertTrue("values-ru" in translations)
    }

    @Test
    fun everyLanguageSaysTheSameThingsAsEnglish() {
        for ((folder, translated) in translations) {
            assertEquals("strings of $folder", english.strings.keys, translated.strings.keys)
            assertEquals("plurals of $folder", english.plurals.keys, translated.plurals.keys)
        }
    }

    @Test
    fun everyLanguageKeepsTheBlanksOfEnglish() {
        for ((folder, translated) in translations) {
            for ((name, text) in english.strings) {
                assertEquals("$folder/$name", blanks(text), blanks(translated.strings.getValue(name)))
            }
            for ((name, forms) in english.plurals) {
                val expected = blanks(forms.getValue("other"))
                for ((quantity, text) in translated.plurals.getValue(name)) {
                    assertEquals("$folder/$name#$quantity", expected, blanks(text))
                }
            }
        }
    }

    @Test
    fun blanksAreNumberedSoTranslatorsCanReorderThem() {
        val all = english.strings.values + english.plurals.values.flatMap { it.values }
        for (text in all) {
            assertTrue(text, Regex("""%[sd]""").find(text) == null)
        }
    }

    @Test
    fun pluralsHaveTheFormsTheirLanguageNeeds() {
        for ((name, forms) in english.plurals) {
            assertEquals(name, setOf("one", "other"), forms.keys)
        }
        for ((name, forms) in translations.getValue("values-ru").plurals) {
            assertEquals(name, setOf("one", "few", "many", "other"), forms.keys)
        }
    }

    /**
     * The spoken phrases the app tells people to say must be ones the text
     * pipeline acts on. The lists are read from its source, so a phrase that
     * only looks plausible fails here, in every language.
     */
    @Test
    fun everySpokenPhraseTheAppNamesIsOneThePipelineActsOn() {
        val core = File("../../../core/ramble-text/src")
        val real = phrases(File(core, "clean.rs"), "CORRECTIONS") +
            phrases(File(core, "clean.rs"), "PARAGRAPH_COMMANDS") +
            phrases(File(core, "lists.rs"), "BULLET_CUES")
        assertTrue("scratch that" in real && "новый пункт" in real)

        val naming = listOf(
            "settings_paragraphs_note",
            "settings_corrections_note",
            "guide_clean_body",
            "onboarding_words_tip",
        )
        val quoted = Regex("""[“„«"‚‘‹]([^“”„«»"‚‘’‹›]+)[”“»"’‘›]""")
        for ((folder, strings) in translations + ("values" to english)) {
            for (name in naming) {
                val named = quoted.findAll(strings.strings.getValue(name)).map { it.groupValues[1].trim() }.toList()
                assertTrue("$folder/$name names no phrase", named.isNotEmpty())
                for (phrase in named) {
                    assertTrue("$folder/$name names “$phrase”, which does nothing", phrase.lowercase() in real)
                }
            }
        }
    }

    private fun phrases(source: File, table: String): Set<String> {
        val body = source.readText().substringAfter("const $table: &[&[&str]] = &[").substringBefore("];")
        return Regex("""&\[([^\]]*)]""").findAll(body).map { group ->
            Regex(""""([^"]+)"""").findAll(group.groupValues[1]).joinToString(" ") { it.groupValues[1] }
        }.toSet()
    }
}
