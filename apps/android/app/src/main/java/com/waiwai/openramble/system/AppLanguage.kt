package com.waiwai.openramble.system

import android.app.Activity
import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Build
import android.os.LocaleList
import java.io.File
import java.util.Locale

/** One language the app's own text can be in, under the name its speakers use. */
data class Language(val tag: String, val name: String)

/**
 * The language of the app's own text.
 *
 * Until the person chooses, the app follows the device. On Android 13 and
 * later the system keeps the choice (`LocaleManager`), so it also appears in
 * the system's per-app language settings. On Android 10 to 12 the choice is a
 * one-line file. Either way, every surface that draws text outside the
 * activity (the keyboard, the tile, the widget, the notification) takes its
 * strings from [localized], so none of them depends on how far the system
 * carries the choice by itself.
 */
object AppLanguage {
    /** Every language the app ships, in the fixed order of the list. */
    val all: List<Language> = listOf(
        Language("cs", "Čeština"),
        Language("da", "Dansk"),
        Language("de", "Deutsch"),
        Language("et", "Eesti"),
        Language("en", "English"),
        Language("es", "Español"),
        Language("fr", "Français"),
        Language("hr", "Hrvatski"),
        Language("it", "Italiano"),
        Language("lv", "Latviešu"),
        Language("lt", "Lietuvių"),
        Language("hu", "Magyar"),
        Language("mt", "Malti"),
        Language("nl", "Nederlands"),
        Language("pl", "Polski"),
        Language("pt", "Português"),
        Language("ro", "Română"),
        Language("sk", "Slovenčina"),
        Language("sl", "Slovenščina"),
        Language("fi", "Suomi"),
        Language("sv", "Svenska"),
        Language("el", "Ελληνικά"),
        Language("bg", "Български"),
        Language("ru", "Русский"),
        Language("uk", "Українська"),
        Language("he", "עברית"),
    )

    private const val FALLBACK = "en"

    /** The shipped language a locale tag belongs to: "pt-BR" is "pt", "iw-IL" is "he". */
    fun supported(tag: String): String? {
        val language = tag.trim().substringBefore('-').substringBefore('_').lowercase(Locale.ROOT)
        val code = if (language == "iw") "he" else language
        return code.takeIf { wanted -> all.any { it.tag == wanted } }
    }

    /** The language the app is in when it follows a device with these languages. */
    fun deviceLanguage(deviceTags: List<String>): String =
        deviceTags.firstNotNullOfOrNull(::supported) ?: FALLBACK

    /** The list as the person sees it: the device's own languages first, then the rest. */
    fun ordered(deviceTags: List<String>): List<Language> {
        val first = deviceTags.mapNotNull(::supported).distinct()
            .map { tag -> all.first { it.tag == tag } }
        return first + all.filterNot { it in first }
    }

    /**
     * What to keep when the person picks [tag]: nothing when it is the language
     * the device gives anyway, so the app goes back to following the device.
     */
    fun choiceFor(tag: String, deviceTags: List<String>): String? =
        supported(tag)?.takeUnless { it == deviceLanguage(deviceTags) }

    /** The language the app's text is in right now. */
    fun current(context: Context): String =
        chosen(context) ?: deviceLanguage(deviceTags(context))

    fun name(tag: String): String = all.firstOrNull { it.tag == tag }?.name ?: tag

    /** The languages set on the device itself, whatever the app was told. */
    fun deviceTags(context: Context): List<String> {
        val locales = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.getSystemService(LocaleManager::class.java)?.systemLocales
        } else {
            null
        } ?: Resources.getSystem().configuration.locales
        return List(locales.size()) { locales[it].toLanguageTag() }
    }

    /** The person's own choice, or null while the app follows the device. */
    fun chosen(context: Context): String? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val locales = context.getSystemService(LocaleManager::class.java)?.applicationLocales
            if (locales == null || locales.isEmpty) null else supported(locales[0].toLanguageTag())
        } else {
            choiceFile(context).read()
        }

    /** Switches the app to [tag] and redraws the screen in it. */
    fun choose(activity: Activity, tag: String) {
        val choice = choiceFor(tag, deviceTags(activity))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.getSystemService(LocaleManager::class.java)?.applicationLocales =
                if (choice == null) LocaleList.getEmptyLocaleList() else LocaleList.forLanguageTags(choice)
        } else {
            choiceFile(activity).write(choice)
            DictationWidgetProvider.refresh(activity.applicationContext)
            activity.recreate()
        }
    }

    /**
     * A context whose strings, plurals and layout direction are in the chosen
     * language: [context] itself when it already is, or when nothing is chosen.
     */
    fun localized(context: Context): Context {
        val tag = chosen(context) ?: return context
        val config = Configuration(context.resources.configuration)
        if (supported(config.locales[0].toLanguageTag()) == tag) return context
        config.setLocale(Locale.forLanguageTag(tag))
        return context.createConfigurationContext(config)
    }

    /**
     * The locale dates, times and letter case follow in [context]: the one its
     * strings are in. A device in a language the app does not ship reads
     * English, so its dates are English too.
     */
    fun locale(context: Context): Locale {
        val first = context.resources.configuration.locales[0]
        return if (supported(first.toLanguageTag()) != null) first else Locale.ENGLISH
    }

    /**
     * After an update from Android 12 to 13 the choice made on the old system
     * is handed to the new one, once.
     */
    fun handOverToSystem(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val file = choiceFile(context)
        val tag = file.read() ?: return
        context.getSystemService(LocaleManager::class.java)?.applicationLocales =
            LocaleList.forLanguageTags(tag)
        file.write(null)
    }

    private fun choiceFile(context: Context) = LanguageChoiceFile(File(context.filesDir, "language"))
}

/** The choice on Android 10 to 12: one line holding a language tag, or no file at all. */
class LanguageChoiceFile(private val file: File) {
    fun read(): String? =
        runCatching { file.readText() }.getOrNull()?.let(AppLanguage::supported)

    fun write(tag: String?) {
        if (tag == null) {
            file.delete()
        } else {
            file.parentFile?.mkdirs()
            file.writeText(tag)
        }
    }
}
