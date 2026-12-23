package com.waiwai.openramble.model

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.time.LocalDate
import java.util.concurrent.Executor

/** What was dictated on one calendar day. [day] is `YYYYMMDD` where the person was. */
@Serializable
data class DailyActivity(val day: Int, val words: Long, val takes: Int) {
    val date: LocalDate get() = LocalDate.of(day / 10_000, day / 100 % 100, day % 100)
}

/**
 * Numbers about dictation: how many words, on which day, and how fast. A port
 * of `core/ramble-history/src/stats.rs`. Only counters and calendar days are
 * kept: no words, no file names, nothing that says what a dictation was about.
 */
@Serializable
data class RambleStats(
    @SerialName("total_words") val totalWords: Long = 0,
    @SerialName("total_speaking_seconds") val totalSpeakingSeconds: Double = 0.0,
    @SerialName("total_takes") val totalTakes: Long = 0,
    @SerialName("daily_activity") val dailyActivity: List<DailyActivity> = emptyList(),
) {
    /** The counters after one more dictation, said on [day]. */
    fun with(words: Long, speakingSeconds: Double, day: Int): RambleStats {
        val known = dailyActivity.find { it.day == day } ?: DailyActivity(day, words = 0, takes = 0)
        val counted = known.copy(words = known.words + words, takes = known.takes + 1)
        return copy(
            totalWords = totalWords + words,
            totalSpeakingSeconds = totalSpeakingSeconds + if (speakingSeconds.isFinite()) speakingSeconds.coerceAtLeast(0.0) else 0.0,
            totalTakes = totalTakes + 1,
            dailyActivity = (dailyActivity.filter { it.day != day } + counted).sortedBy { it.day },
        )
    }

    /** The numbers of two devices of one person, together. */
    operator fun plus(other: RambleStats): RambleStats = RambleStats(
        totalWords = totalWords + other.totalWords,
        totalSpeakingSeconds = totalSpeakingSeconds + other.totalSpeakingSeconds,
        totalTakes = totalTakes + other.totalTakes,
        dailyActivity = (dailyActivity + other.dailyActivity).groupBy { it.day }.toSortedMap().map { (day, all) ->
            DailyActivity(day, words = all.sumOf { it.words }, takes = all.sumOf { it.takes })
        },
    )

    /** What the page of numbers says when it is opened on [today]. */
    fun numbers(today: LocalDate): Numbers {
        // How many days ago, and how much was said. A clock that was wrong for
        // a while leaves days that have not come yet: they wait.
        val days = dailyActivity
            .mapNotNull { entry -> dateOf(entry)?.let { today.toEpochDay() - it.toEpochDay() to entry.words } }
            .filter { (ago, _) -> ago >= 0 }
            .toMap()
        // Today may still come, so a row that ended yesterday is not broken.
        val latest = if (0L in days) 0L else 1L
        val first = days.keys.maxOrNull() ?: 0
        val window = WINDOWS.firstOrNull { first < it } ?: WINDOWS.last()
        val minutes = totalSpeakingSeconds / 60
        return Numbers(
            words = totalWords,
            wordsPerMinute = if (minutes > 0) totalWords / minutes else 0.0,
            minutesSaved = (totalWords / TYPING_WORDS_PER_MINUTE - minutes).coerceAtLeast(0.0),
            daysInARow = generateSequence(latest) { it + 1 }.takeWhile { it in days }.count(),
            today = today,
            days = List(window) { days[window - 1L - it] ?: 0 },
        )
    }

    /**
     * The days of the picture of the year, up to [today] and without a gap: from the first of the month
     * eleven months ago, or, if that came later, of the month in which something was said for the first
     * time. Empty when nothing was said in them.
     */
    fun year(today: LocalDate): List<DailyActivity> {
        // A clock that was wrong for a while leaves days that have not come yet: they wait.
        val known = dailyActivity
            .mapNotNull { entry -> dateOf(entry)?.let { it to entry } }
            .filter { (date, _) -> date <= today }
            .toMap()
        val first = known.filterValues { it.words > 0 }.keys.minOrNull() ?: return emptyList()
        val start = maxOf(first, today.minusMonths(11)).withDayOfMonth(1)
        return generateSequence(start) { it.plusDays(1) }.takeWhile { it <= today }
            .map { date -> known[date] ?: DailyActivity(numberOf(date), words = 0, takes = 0) }
            .toList()
            .takeIf { days -> days.any { it.words > 0 } }.orEmpty()
    }

    companion object {
        /** How fast people type on average, to say what speaking saved. */
        const val TYPING_WORDS_PER_MINUTE = 53.0

        /** The page shows four weeks at first, then eight, then twelve. */
        private val WINDOWS = listOf(28, 56, 84)

        /** Null for a number that is no day of the calendar. */
        private fun dateOf(entry: DailyActivity): LocalDate? = runCatching { entry.date }.getOrNull()

        /** The day as it is kept: `YYYYMMDD`. */
        fun numberOf(day: LocalDate): Int = day.year * 10_000 + day.monthValue * 100 + day.dayOfMonth

        /**
         * Words as a person counts them: a run of letters and digits. An apostrophe
         * or a hyphen does not end one, and a dash on its own is none.
         */
        fun countWords(text: String): Long {
            var count = 0L
            var inside = false
            text.codePoints().forEach { letter ->
                if (Character.isAlphabetic(letter) || Character.getType(letter).toByte() in NUMBERS) {
                    if (!inside) count++
                    inside = true
                } else if (letter !in JOINERS && letter !in 0x300..0x36f && letter !in 0x591..0x5c7) {
                    inside = false
                }
            }
            return count
        }

        private val NUMBERS = setOf(Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER)
        private val JOINERS = setOf('\''.code, '’'.code, '-'.code)
    }
}

/** What the page of numbers says on the day it is opened. */
data class Numbers(
    val words: Long,
    val wordsPerMinute: Double,
    /** How much longer typing the same words would have taken. */
    val minutesSaved: Double,
    val daysInARow: Int,
    /** The last of [days]. */
    val today: LocalDate,
    /** The words of each day, up to today. */
    val days: List<Long>,
) {
    fun dateOf(day: Int): LocalDate = today.minusDays((days.lastIndex - day).toLong())
}

/** [reader] reads the file, away from the thread that draws. [onTake] hears of every dictation that is counted. */
class RambleStatsStore(
    private val file: File,
    reader: Executor = Executor { it.run() },
    private val onTake: () -> Unit = {},
) {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }
    private val _stats = MutableStateFlow(RambleStats())
    val stats: StateFlow<RambleStats> = _stats.asStateFlow()

    private var loaded = false

    init {
        reader.execute(::load)
    }

    @Synchronized
    fun recordTake(words: Long, speakingSeconds: Double, day: LocalDate = LocalDate.now()) {
        load()
        val next = _stats.value.with(words, speakingSeconds, RambleStats.numberOf(day))
        _stats.value = next
        // Numbers are not worth a lost dictation: with a full disk the next take writes them down.
        runCatching {
            file.parentFile?.mkdirs()
            val fresh = File(file.parentFile, "${file.name}.tmp")
            fresh.writeText(json.encodeToString(next))
            if (!fresh.renameTo(file)) {
                fresh.copyTo(file, overwrite = true)
                fresh.delete()
            }
        }
        onTake()
    }

    /** Reads the file once. Whoever needs the numbers before that reads them first. */
    @Synchronized
    fun load() {
        if (loaded) return
        loaded = true
        runCatching { json.decodeFromString<RambleStats>(file.readText()) }.onSuccess { _stats.value = it }
    }
}
