package com.waiwai.openramble

import com.waiwai.openramble.model.DictionaryException
import com.waiwai.openramble.model.DictionaryProblem
import com.waiwai.openramble.model.DictionarySyncLink
import com.waiwai.openramble.model.DictionaryTransfer
import com.waiwai.openramble.model.LabelCase
import com.waiwai.openramble.model.TakeFailure
import com.waiwai.openramble.model.TextFlow
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.system.AudioImportException
import com.waiwai.openramble.system.LanguageChoiceFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.util.Locale

class LanguageTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val shipped = setOf(
        "en", "ru", "bg", "hr", "cs", "da", "nl", "et", "fi", "fr", "de", "el", "he",
        "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "uk",
    )

    @Test
    fun theListHoldsTwentySixLanguagesInTheFixedOrder() {
        assertEquals(
            listOf(
                "Čeština", "Dansk", "Deutsch", "Eesti", "English", "Español", "Français", "Hrvatski",
                "Italiano", "Latviešu", "Lietuvių", "Magyar", "Malti", "Nederlands", "Polski",
                "Português", "Română", "Slovenčina", "Slovenščina", "Suomi", "Svenska", "Ελληνικά",
                "Български", "Русский", "Українська", "עברית",
            ),
            AppLanguage.all.map { it.name },
        )
        assertEquals(shipped, AppLanguage.all.map { it.tag }.toSet())
        assertEquals(26, AppLanguage.all.size)
    }

    @Test
    fun theDevicesOwnLanguagesComeFirst() {
        val ordered = AppLanguage.ordered(listOf("ru-RU", "ja-JP", "en-US", "ru-BY"))
        assertEquals(listOf("ru", "en", "cs", "da", "de", "et", "es"), ordered.take(7).map { it.tag })
        assertEquals(26, ordered.size)
        assertEquals(shipped, ordered.map { it.tag }.toSet())

        // A device in a language the app does not ship gets the list as it is.
        assertEquals(AppLanguage.all, AppLanguage.ordered(listOf("ja-JP")))
    }

    @Test
    fun aLocaleTagBelongsToOneShippedLanguageOrToNone() {
        assertEquals("pt", AppLanguage.supported("pt-BR"))
        assertEquals("he", AppLanguage.supported("iw-IL"))
        assertEquals("he", AppLanguage.supported("he"))
        assertEquals("en", AppLanguage.supported("en_GB"))
        assertEquals("ru", AppLanguage.supported(" RU \n"))
        assertNull(AppLanguage.supported("ja-JP"))
        assertNull(AppLanguage.supported(""))
    }

    @Test
    fun untilThePersonChoosesTheAppFollowsTheDevice() {
        assertEquals("ru", AppLanguage.deviceLanguage(listOf("ja-JP", "ru-RU", "en-US")))
        assertEquals("en", AppLanguage.deviceLanguage(listOf("ja-JP")))
        assertEquals("en", AppLanguage.deviceLanguage(emptyList()))
    }

    @Test
    fun choosingTheDevicesLanguageGoesBackToFollowingTheDevice() {
        val device = listOf("ru-RU", "en-US")
        assertEquals("he", AppLanguage.choiceFor("he", device))
        assertEquals("en", AppLanguage.choiceFor("en", device))
        assertNull(AppLanguage.choiceFor("ru", device))
        assertNull(AppLanguage.choiceFor("xx", device))
    }

    @Test
    fun theChoiceIsKeptAcrossLaunchesOnOlderAndroid() {
        val file = File(tmp.root, "files/language")
        assertNull(LanguageChoiceFile(file).read())

        LanguageChoiceFile(file).write("he")
        assertEquals("he", LanguageChoiceFile(file).read())

        LanguageChoiceFile(file).write("ru")
        assertEquals("ru", LanguageChoiceFile(file).read())

        LanguageChoiceFile(file).write(null)
        assertNull(LanguageChoiceFile(file).read())
        assertFalse(file.exists())
    }

    @Test
    fun aDamagedChoiceReadsAsNoChoice() {
        val file = File(tmp.root, "language")
        file.writeText("not a language")
        assertNull(LanguageChoiceFile(file).read())
        file.writeText("iw\n")
        assertEquals("he", LanguageChoiceFile(file).read())
    }

    @Test
    fun theSystemIsToldTheSameLanguagesTheListOffers() {
        // Android's own codes still say "iw" for Hebrew.
        val forSystem = shipped.map { if (it == "he") "iw" else it }.toSet()

        val config = File("src/main/res/xml/locales_config.xml").readText()
        val declared = Regex("""android:name="([^"]+)"""").findAll(config).map { it.groupValues[1] }.toSet()
        assertEquals(forSystem, declared)

        val gradle = File("build.gradle.kts").readText()
        val block = gradle.substringAfter("localeFilters += listOf(").substringBefore(")")
        val kept = Regex(""""([a-z]+)"""").findAll(block).map { it.groupValues[1] }.toSet()
        assertEquals(forSystem, kept)
    }

    @Test
    fun labelsAreLowercaseAndNamesKeepTheirCapitals() {
        val english = Locale.ENGLISH
        assertEquals("say anything.", LabelCase.text("Say anything.", english))
        assertEquals("download · 486 MB", LabelCase.text("Download · 486 MB", english))
        assertEquals("OpenRamble Voice keyboard", LabelCase.text("OpenRamble Voice keyboard", english))
        assertEquals("Clean Verbatim and commands", LabelCase.text("Clean Verbatim and commands", english))
        assertEquals("your words and Mac sync", LabelCase.text("Your words and Mac sync", english))
        assertEquals("import JSON", LabelCase.text("Import JSON", english))
        assertEquals("writing · 42%", LabelCase.text("Writing · 42%", english))
        assertEquals("слушаю…", LabelCase.text("Слушаю…", Locale.forLanguageTag("ru")))
        assertEquals("скачать · 486 МБ", LabelCase.text("Скачать · 486 МБ", Locale.forLanguageTag("ru")))
        // English read on a Turkish device keeps its dotted i.
        assertEquals("interface language", LabelCase.text("Interface language", english))
    }

    @Test
    fun aTakesWordsRunTheWayItsFirstLetterDoes() {
        assertFalse(TextFlow.isRightToLeft("Buy oat milk"))
        assertTrue(TextFlow.isRightToLeft("שלום OpenRamble"))
        assertFalse(TextFlow.isRightToLeft("OpenRamble שלום"))
        assertTrue(TextFlow.isRightToLeft("123, שלום"))
        assertFalse(TextFlow.isRightToLeft("… 42"))
        assertFalse(TextFlow.isRightToLeft(""))
    }

    @Test
    fun aFailedFileIsToldByItsKindNotByItsWords() {
        assertEquals(
            TakeFailure.FILE_NO_SOUND,
            AudioImportException.failureOf(AudioImportException(TakeFailure.FILE_NO_SOUND)),
        )
        assertEquals(
            TakeFailure.FILE_NOT_ON_PHONE,
            AudioImportException.failureOf(AudioImportException(TakeFailure.FILE_NOT_ON_PHONE)),
        )
        // The same English sentence from anywhere else means nothing to the app.
        assertEquals(
            TakeFailure.FILE_UNREADABLE,
            AudioImportException.failureOf(IOException("This file has no sound in it.")),
        )
    }

    @Test
    fun aRefusedDictionaryIsToldByItsKind() {
        assertEquals(DictionaryProblem.NOT_A_DICTIONARY, problemOf { DictionaryTransfer.readBundle("{}") })
        assertEquals(
            DictionaryProblem.NOT_A_SYNC_LINK,
            problemOf { DictionarySyncLink.decode("https://example.com/dictionary") },
        )
        val newer = problemOf { DictionaryTransfer.readBundle("""{"openRambleDictionary": 99}""") }
        assertEquals(DictionaryProblem.FILE_NEEDS_NEWER_APP, newer)
    }

    private fun problemOf(block: () -> Unit): DictionaryProblem {
        try {
            block()
        } catch (error: DictionaryException) {
            return error.problem
        }
        fail("the dictionary was taken")
        throw AssertionError()
    }
}
