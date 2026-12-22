package com.waiwai.openramble.model

import android.content.Context
import android.content.res.Resources
import android.icu.text.DateFormat
import androidx.annotation.StringRes
import com.waiwai.openramble.R
import com.waiwai.openramble.system.AppLanguage
import java.time.ZoneId
import java.util.Date

/**
 * Where the app's kinds become its words. Failures, day headings and counts
 * are kept as values everywhere else; here each one is given a string, a
 * plural or a date in the language the app is in.
 */
object Wording {
    @StringRes
    fun failure(failure: TakeFailure?): Int = when (failure) {
        TakeFailure.INTERRUPTED -> R.string.failure_interrupted
        TakeFailure.RECORDING_MISSING -> R.string.failure_recording_missing
        TakeFailure.FILE_NO_SOUND -> R.string.failure_file_no_sound
        TakeFailure.FILE_NOT_ON_PHONE -> R.string.failure_file_not_on_phone
        TakeFailure.FILE_UNREADABLE -> R.string.failure_file_unreadable
        TakeFailure.NOT_WRITTEN, null -> R.string.failure_not_written
    }

    @StringRes
    fun modelFailure(reason: ModelFailure): Int = when (reason) {
        ModelFailure.DOWNLOAD_STOPPED -> R.string.setup_failed_stopped
        ModelFailure.DAMAGED -> R.string.setup_failed_damaged
    }

    @StringRes
    fun toneStyle(style: ToneStyle): Int = when (style) {
        ToneStyle.AUTO -> R.string.tone_auto
        ToneStyle.CASUAL -> R.string.tone_casual
        ToneStyle.PROSE -> R.string.tone_prose
        ToneStyle.LITERAL -> R.string.tone_literal
        ToneStyle.CODE_TERMINAL -> R.string.tone_code
    }

    @StringRes
    fun shapeRecipe(recipe: ShapeRecipe): Int = when (recipe) {
        ShapeRecipe.ORIGINAL -> R.string.shape_original
        ShapeRecipe.BULLETS -> R.string.shape_bullets
        ShapeRecipe.ACTION_ITEMS -> R.string.shape_action_items
        ShapeRecipe.EMAIL -> R.string.shape_email
        ShapeRecipe.SPEC -> R.string.shape_spec
        ShapeRecipe.SHORTEN -> R.string.shape_shorten
        ShapeRecipe.POST -> R.string.shape_post
    }

    @StringRes
    fun notesLayout(mode: VaultMode): Int = when (mode) {
        VaultMode.ONE_FILE_PER_TAKE -> R.string.notes_layout_each
        VaultMode.DAILY_VOICE_LOG -> R.string.notes_layout_daily
    }

    /** What an import of a dictionary file or link changed. */
    fun dictionarySummary(resources: Resources, result: DictionaryMergeResult): String = when {
        result.added == 0 && result.updated == 0 -> resources.getString(R.string.dictionary_nothing_new)
        result.updated == 0 ->
            resources.getQuantityString(R.plurals.dictionary_added, result.added, result.added)
        result.added == 0 ->
            resources.getQuantityString(R.plurals.dictionary_changed, result.updated, result.updated)
        else -> resources.getString(R.string.dictionary_added_and_changed, result.added, result.updated)
    }

    /** Why a dictionary file or link was not taken; [otherwise] words a failure the dictionary did not name. */
    fun dictionaryProblem(resources: Resources, error: Throwable, @StringRes otherwise: Int): String {
        val problem = error as? DictionaryException ?: return resources.getString(otherwise)
        return when (problem.problem) {
            DictionaryProblem.NOT_A_DICTIONARY -> resources.getString(R.string.dictionary_not_a_dictionary)
            DictionaryProblem.FILE_NEEDS_NEWER_APP ->
                resources.getString(R.string.dictionary_file_needs_newer, problem.format)
            DictionaryProblem.NOT_A_SYNC_LINK -> resources.getString(R.string.dictionary_not_a_link)
            DictionaryProblem.LINK_UNREADABLE -> resources.getString(R.string.dictionary_link_unreadable)
            DictionaryProblem.LINK_NEEDS_NEWER_APP ->
                resources.getString(R.string.dictionary_link_needs_newer, problem.format)
            DictionaryProblem.LINK_TOO_LARGE -> resources.getString(R.string.dictionary_link_too_large)
        }
    }

    /** How long the download still takes, from [DownloadPace.minutesLeft]. */
    fun minutesLeft(resources: Resources, minutes: Int): String =
        if (minutes <= 0) {
            resources.getString(R.string.setup_less_than_minute)
        } else {
            resources.getQuantityString(R.plurals.setup_minutes_left, minutes, minutes)
        }

    /** The heading over a day's takes: a word for the nearest days, then the date as the language writes it. */
    fun dayLabel(context: Context, label: DayLabel): String = when (label) {
        DayLabel.Today -> context.getString(R.string.day_today)
        DayLabel.Yesterday -> context.getString(R.string.day_yesterday)
        DayLabel.ThisWeek -> context.getString(R.string.day_this_week)
        is DayLabel.OnDate -> {
            val skeleton = if (label.withYear) DateFormat.YEAR_MONTH_DAY else DateFormat.MONTH_DAY
            val start = label.date.atStartOfDay(ZoneId.systemDefault()).toInstant()
            DateFormat.getInstanceForSkeleton(skeleton, AppLanguage.locale(context)).format(Date.from(start))
        }
    }

    /** When a take was made and how long it runs: the clock as the person set it, 12 or 24 hours. */
    fun takeMeta(context: Context, take: Take): String {
        val skeleton = if (android.text.format.DateFormat.is24HourFormat(context)) "Hm" else "hm"
        val time = DateFormat.getInstanceForSkeleton(skeleton, AppLanguage.locale(context))
            .format(Date(take.createdAtMs))
        return if (take.durationSec >= 0.5) {
            "$time · ${TimeFormatting.duration(take.durationSec)}"
        } else {
            time
        }
    }
}
