package com.waiwai.openramble.model

import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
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

@Serializable
data class Take(
    val id: String = UUID.randomUUID().toString(),
    val createdAtMs: Long = System.currentTimeMillis(),
    val durationSec: Double = 0.0,
    val audioFileName: String? = null,
    val text: String = "",
    val words: List<TimedWord> = emptyList(),
    val state: TakeState = TakeState.WRITING,
    val errorDetail: String? = null,
) {
    val hasWords: Boolean
        get() = state == TakeState.WRITTEN && text.isNotBlank()

    fun metaLabel(zone: ZoneId = ZoneId.systemDefault()): String {
        val time = TIME_FORMAT.format(Instant.ofEpochMilli(createdAtMs).atZone(zone))
        return if (durationSec >= 0.5) {
            "$time · ${TimeFormatting.duration(durationSec)}"
        } else {
            time
        }
    }

    companion object {
        private val TIME_FORMAT = DateTimeFormatter.ofPattern("HH:mm", Locale.getDefault())
    }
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
    fun label(progress: Float?): String {
        if (progress == null || progress <= 0f) return "writing"
        val pct = (progress * 100f).toInt().coerceIn(1, 99)
        return "writing · $pct%"
    }
}

data class DayGroup(
    val title: String,
    val takes: List<Take>,
)

object TakeGrouping {
    private val MONTH_DAY = DateTimeFormatter.ofPattern("MMMM d", Locale.getDefault())
    private val MONTH_DAY_YEAR = DateTimeFormatter.ofPattern("MMMM d, yyyy", Locale.getDefault())

    fun groupByDay(
        takes: List<Take>,
        today: LocalDate = LocalDate.now(),
        zone: ZoneId = ZoneId.systemDefault(),
    ): List<DayGroup> {
        if (takes.isEmpty()) return emptyList()
        val sorted = takes.sortedByDescending { it.createdAtMs }
        val grouped = LinkedHashMap<String, MutableList<Take>>()
        for (take in sorted) {
            val date = Instant.ofEpochMilli(take.createdAtMs).atZone(zone).toLocalDate()
            val label = when {
                date == today -> "today"
                date == today.minusDays(1) -> "yesterday"
                date.isAfter(today.minusDays(7)) -> "this week"
                date.year == today.year -> MONTH_DAY.format(date).lowercase(Locale.getDefault())
                else -> MONTH_DAY_YEAR.format(date).lowercase(Locale.getDefault())
            }
            grouped.getOrPut(label) { mutableListOf() }.add(take)
        }
        return grouped.map { (title, items) -> DayGroup(title, items) }
    }

    fun filter(takes: List<Take>, query: String): List<Take> {
        val terms = query.trim().lowercase(Locale.getDefault()).split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (terms.isEmpty()) return takes
        return takes.filter { take ->
            val hay = take.text.lowercase(Locale.getDefault())
            terms.all { hay.contains(it) }
        }
    }
}
