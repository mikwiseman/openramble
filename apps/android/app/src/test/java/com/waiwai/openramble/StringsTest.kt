package com.waiwai.openramble

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import java.util.Locale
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
                "string" -> if (element.getAttribute("translatable") != "false") strings[name] = unescape(element.textContent)
                "plurals" -> {
                    val forms = LinkedHashMap<String, String>()
                    val items = element.getElementsByTagName("item")
                    for (item in 0 until items.length) {
                        val form = items.item(item) as Element
                        forms[form.getAttribute("quantity")] = unescape(form.textContent)
                    }
                    plurals[name] = forms
                }
            }
        }
        return Strings(strings, plurals)
    }

    /** The text as Android hands it to the app: `\'`, `\"`, `\\`, `\@`, `\?` and `\n` undone. */
    private fun unescape(text: String): String =
        Regex("""\\(.)""").replace(text) { if (it.groupValues[1] == "n") "\n" else it.groupValues[1] }

    private val english = read(File(resources, "values/strings.xml"))

    /** Every translation, by its folder name: "values-ru", "values-de", "values-iw". */
    private val translations: Map<String, Strings> =
        resources.listFiles { dir -> dir.isDirectory && dir.name.startsWith("values-") }.orEmpty()
            .map { File(it, "strings.xml") }
            .filter { it.exists() }
            .associate { it.parentFile.name to read(it) }

    private fun blanks(text: String): List<String> =
        Regex("""%(\d+\$)?[sd]""").findAll(text).map { it.value }.sorted().toList()

    @Test
    fun everyLanguageTheSystemIsToldOfHasItsWords() {
        val config = File(resources, "xml/locales_config.xml").readText()
        val declared = Regex("""android:name="([^"]+)"""").findAll(config).map { it.groupValues[1] }.toList()
        assertEquals(26, declared.size)
        assertEquals(declared.filter { it != "en" }.map { "values-$it" }.toSet(), translations.keys)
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

    /**
     * Words written into the code are English in every language. Whatever a
     * screen, the keyboard or a notification shows comes from the resources.
     */
    @Test
    fun noScreenHasWordsWrittenIntoItsCode() {
        val names = setOf(
            // The licences are legal texts under their own names, and the brand line is drawn like a logo.
            "OpenRamble (MIT)", "Third-party notices", "Onest Font (SIL OFL 1.1)", "Geologica Font (SIL OFL 1.1)",
            "OpenRamble Dictionary.json", "OPENRAMBLE // BAUSPIEL",
            // The name of an animation, seen only in developer tools.
            "Record shape",
        )
        val code = File("src/main/java/com/waiwai/openramble")
        val shown = File(code, "ui").walkTopDown().filter { it.extension == "kt" }.toList() + listOf(
            "MainActivity.kt", "system/OpenRambleImeService.kt", "system/RecordingService.kt",
            "system/DictationTileService.kt", "system/DictationWidgetProvider.kt",
        ).map { File(code, it) }
        val literal = Regex(""""((?:[^"\\]|\\.)*)"""")
        val template = Regex("""\$\{[^}]*\}?|\$\w+""")
        // A word with a capital, or two words in a row; an address, a file name or a key has neither.
        val words = Regex("""(^|[\s(·])\p{Lu}\p{L}+|\p{L}{2,} \p{L}+""")
        val technical = Regex("""^\S*[./_:]\S*$""")
        val left = shown.flatMap { file ->
            file.readLines().withIndex()
                .filterNot { (_, line) -> Regex("""^\s*(//|\*|/\*|@|import|require|throw|check)""").containsMatchIn(line) || "Exception(" in line || "error(" in line }
                .flatMap { (at, line) -> literal.findAll(line).map { Triple(file.name, at + 1, it.groupValues[1]) } }
                .filter { (_, _, text) ->
                    val plain = template.replace(text, "")
                    text !in names && !technical.matches(plain) && words.containsMatchIn(plain)
                }
        }
        assertEquals(emptyList<Any>(), left)
    }

    @Test
    fun blanksAreNumberedSoTranslatorsCanReorderThem() {
        val all = english.strings.values + english.plurals.values.flatMap { it.values }
        for (text in all) {
            assertTrue(text, Regex("""%[sd]""").find(text) == null)
        }
    }

    /**
     * A string with blanks goes through String.format, as getString(id, args)
     * does, so a percent sign that is not a blank must be stored doubled: one
     * stored single throws when the screen draws it ("45 %" too).
     */
    @Test
    fun everyStringWithBlanksFormatsAsEnglishDoes() {
        fun format(text: String, like: String): String {
            val count = blanks(like).maxOfOrNull { it.substringAfter('%').substringBefore('$').toInt() } ?: 0
            val values = Array<Any>(count) { index -> if ("%${index + 1}\$d" in like) 7 else "x" }
            return String.format(Locale.ROOT, text, *values)
        }
        for ((folder, translated) in translations) {
            for ((name, text) in english.strings) {
                if (blanks(text).isEmpty()) continue
                val shown = format(translated.strings.getValue(name), text)
                assertEquals("$folder/$name: $shown", format(text, text).count { it == '%' }, shown.count { it == '%' })
            }
            for ((name, forms) in english.plurals) {
                val other = forms.getValue("other")
                for ((quantity, text) in translated.plurals.getValue(name)) {
                    val shown = format(text, other)
                    assertEquals("$folder/$name#$quantity: $shown", format(other, other).count { it == '%' }, shown.count { it == '%' })
                }
            }
        }
    }

    @Test
    fun pluralsHaveTheFormsTheirLanguageNeeds() {
        // Unicode's plural rules: the forms Android asks each language for.
        // A form a language may also have ("many" in French) is allowed; a
        // form Android asks for and does not find reads as "other".
        val needed = mapOf(
            "values" to "one other", "values-ru" to "one few many other",
            "values-bg" to "one other", "values-da" to "one other", "values-nl" to "one other",
            "values-et" to "one other", "values-fi" to "one other", "values-de" to "one other",
            "values-el" to "one other", "values-hu" to "one other", "values-sv" to "one other",
            "values-fr" to "one other", "values-it" to "one other", "values-pt" to "one other",
            "values-es" to "one other", "values-hr" to "one few other", "values-ro" to "one few other",
            "values-cs" to "one few many other", "values-sk" to "one few many other",
            "values-pl" to "one few many other", "values-uk" to "one few many other",
            "values-lt" to "one few many other", "values-lv" to "zero one other",
            "values-sl" to "one two few other", "values-iw" to "one two other",
            "values-mt" to "one few many other",
        )
        val unicode = setOf("zero", "one", "two", "few", "many", "other")
        assertEquals(needed.keys, translations.keys + "values")
        for ((folder, strings) in translations + ("values" to english)) {
            val required = needed.getValue(folder).split(" ").toSet()
            for ((name, forms) in strings.plurals) {
                assertTrue("$folder/$name has ${forms.keys}, needs $required", forms.keys.containsAll(required))
                assertTrue("$folder/$name has ${forms.keys}", unicode.containsAll(forms.keys))
            }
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
        )
        for ((folder, strings) in translations + ("values" to english)) {
            for (name in naming) {
                val named = quoted(strings.strings.getValue(name))
                assertTrue("$folder/$name names no phrase", named.isNotEmpty())
                for (phrase in named) {
                    assertTrue("$folder/$name names “$phrase”, which does nothing", phrase.lowercase() in real)
                }
            }
        }
    }

    /**
     * What a sentence puts in quotation marks, in each language's own:
     * “…”, „…“, „…”, «…», »…«, ”…”, ‚…‘, ‹…›, ״…״ (Hebrew) and "…".
     */
    private fun quoted(text: String): List<String> {
        val closing = mapOf(
            '“' to "”", '„' to "“”", '«' to "»", '»' to "«", '”' to "”", '"' to "\"",
            '‚' to "‘’", '‘' to "’", '‹' to "›", '›' to "‹", '״' to "״",
        )
        val found = mutableListOf<String>()
        var at = 0
        while (at < text.length) {
            val end = closing[text[at]]?.let { text.indexOfAny(it.toCharArray(), at + 1) } ?: -1
            if (end > at) {
                found += text.substring(at + 1, end).trim()
                at = end + 1
            } else {
                at++
            }
        }
        return found
    }

    private fun phrases(source: File, table: String): Set<String> {
        val body = source.readText().substringAfter("const $table: &[&[&str]] = &[").substringBefore("];")
        return Regex("""&\[([^\]]*)]""").findAll(body).map { group ->
            Regex(""""([^"]+)"""").findAll(group.groupValues[1]).joinToString(" ") { it.groupValues[1] }
        }.toSet()
    }
}
