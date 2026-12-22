package com.waiwai.openramble.model

import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale
import java.util.UUID

@Serializable
data class TimedWord(
    val text: String,
    val startSec: Double,
    val endSec: Double,
)

@Serializable
enum class TakeState {
    WRITING,
    WRITTEN,
    SILENT,
    FAILED,
}

/**
 * Why a take has no words. The reason is kept as a kind, not as a sentence, so
 * it is told in whatever language the app is in when the person looks.
 */
@Serializable
enum class TakeFailure {
    NOT_WRITTEN,
    INTERRUPTED,
    RECORDING_MISSING,
    FILE_NO_SOUND,
    FILE_NOT_ON_PHONE,
    FILE_UNREADABLE,
    NO_SPACE,
}

@Serializable
data class Take(
    val id: String = UUID.randomUUID().toString(),
    val createdAtMs: Long = System.currentTimeMillis(),
    val durationSec: Double = 0.0,
    val audioFileName: String? = null,
    val text: String = "",
    val words: List<TimedWord> = emptyList(),
    val state: TakeState = TakeState.WRITING,
    val failure: TakeFailure? = null,
    val voiceLockSuppressed: Boolean = false,
    val voiceLockPartialFiltered: Boolean = false,
    val rambleGroupId: String? = null,
    val segmentCount: Int = 1,
    val flags: List<MomentFlag> = emptyList(),
    val rawVerbatimText: String? = null,
    val sourceKind: String = "dictation",
    /** Written while nobody looked. With "Never" it stays until the person has read or copied it. */
    val unseen: Boolean = false,
) {
    val hasWords: Boolean
        get() = state == TakeState.WRITTEN && text.isNotBlank()

    /** Spoken into Ramble, and not a file that was opened. */
    val isRecorded: Boolean
        get() = sourceKind == "dictation"

    val hasFlags: Boolean
        get() = flags.isNotEmpty()

    /** Raw Clean Verbatim layer, always preserved beneath Shape It recipes. */
    fun cleanVerbatimText(): String = rawVerbatimText?.takeIf { it.isNotBlank() } ?: text

    /** The person corrected the words: they are now what every shape and part is made of. */
    fun withText(corrected: String): Take = copy(text = corrected, rawVerbatimText = corrected)
}

enum class WordsSize {
    LARGE,
    MEDIUM,
    SMALL;

    companion object {
        fun forText(text: String): WordsSize = when {
            text.length <= 140 -> LARGE
            text.length <= 600 -> MEDIUM
            else -> SMALL
        }
    }
}

object WritingLine {
    /** How far a long take has been written, 1 to 99, or null while there is nothing to show. */
    fun percent(progress: Float?): Int? {
        if (progress == null || progress <= 0f) return null
        return (progress * 100f).toInt().coerceIn(1, 99)
    }
}

/** The heading a day's takes stand under. Its words and date come from the app's language when drawn. */
sealed interface DayLabel {
    data object Today : DayLabel
    data object Yesterday : DayLabel
    data object ThisWeek : DayLabel
    data class OnDate(val date: LocalDate, val withYear: Boolean) : DayLabel
}

data class DayGroup(
    val label: DayLabel,
    val takes: List<Take>,
)

object TakeGrouping {
    fun groupByDay(
        takes: List<Take>,
        today: LocalDate = LocalDate.now(),
        zone: ZoneId = ZoneId.systemDefault(),
    ): List<DayGroup> {
        if (takes.isEmpty()) return emptyList()
        val sorted = takes.sortedByDescending { it.createdAtMs }
        val grouped = LinkedHashMap<DayLabel, MutableList<Take>>()
        for (take in sorted) {
            val date = Instant.ofEpochMilli(take.createdAtMs).atZone(zone).toLocalDate()
            val label = when {
                date == today -> DayLabel.Today
                date == today.minusDays(1) -> DayLabel.Yesterday
                date.isAfter(today.minusDays(7)) -> DayLabel.ThisWeek
                else -> DayLabel.OnDate(date, withYear = date.year != today.year)
            }
            grouped.getOrPut(label) { mutableListOf() }.add(take)
        }
        return grouped.map { (label, items) -> DayGroup(label, items) }
    }

    fun filter(takes: List<Take>, query: String): List<Take> {
        val terms = query.trim().lowercase(Locale.getDefault()).split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (terms.isEmpty()) return takes
        return takes.filter { take ->
            if (take.voiceLockSuppressed) return@filter false
            val hay = take.text.lowercase(Locale.getDefault())
            terms.all { hay.contains(it) }
        }
    }

    fun filterFlagged(takes: List<Take>): List<Take> =
        takes.filter { !it.voiceLockSuppressed && it.flags.isNotEmpty() }
}
