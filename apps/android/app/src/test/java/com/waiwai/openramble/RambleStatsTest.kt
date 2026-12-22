package com.waiwai.openramble

import com.waiwai.openramble.model.RambleStats
import com.waiwai.openramble.model.RambleStatsStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.LocalDate

/** The same rules, and the same numbers, as `core/ramble-history/src/stats.rs`. */
class RambleStatsTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val newYear = LocalDate.of(2027, 1, 1)

    private fun said(vararg days: Pair<LocalDate, Long>) =
        days.fold(RambleStats()) { stats, (day, words) ->
            stats.with(words, 30.0, day.year * 10_000 + day.monthValue * 100 + day.dayOfMonth)
        }

    @Test
    fun wordsAreCountedAsAPersonCountsThem() {
        val counts = mapOf(
            "" to 0,
            " - — … " to 0,
            "Don't stop, it’s a well-known trick." to 6,
            "Привет — это я." to 3,
            "Встретимся в 9:30." to 4,
            "שלום עולם" to 2,
            "cafe\u0301s" to 1,
        )
        counts.forEach { (text, words) -> assertEquals(text, words.toLong(), RambleStats.countWords(text)) }
    }

    @Test
    fun theNumbersAreTheOnesTheOtherPlatformsShow() {
        val file = File(tmp.root, "stats/ramble-stats.json")
        val store = RambleStatsStore(file)
        store.recordTake(159, 60.0, newYear.minusDays(2))
        store.recordTake(106, 60.0, newYear.minusDays(1))
        store.recordTake(200, 90.0, newYear)
        store.recordTake(65, 30.0, newYear)

        val numbers = store.stats.value.numbers(newYear)
        assertEquals(530, numbers.words)
        assertEquals(3, numbers.daysInARow)
        assertEquals(132.5, numbers.wordsPerMinute, 1e-9)
        assertEquals(6.0, numbers.minutesSaved, 1e-9)
        assertEquals(28, numbers.days.size)
        assertEquals(listOf(159L, 106L, 265L), numbers.days.takeLast(3))
        assertEquals(newYear, numbers.dateOf(27))
        assertEquals(LocalDate.of(2026, 12, 30), numbers.dateOf(25))

        assertEquals(store.stats.value, RambleStatsStore(file).stats.value)
        assertFalse(File(file.path + ".tmp").exists())
    }

    @Test
    fun aRowOfDaysEndsWhenADayIsMissed() {
        val stats = said(newYear.minusDays(1) to 10, newYear to 10)
        assertEquals(2, stats.numbers(newYear).daysInARow)
        assertEquals("today may still come", 2, stats.numbers(newYear.plusDays(1)).daysInARow)
        assertEquals(0, stats.numbers(newYear.plusDays(2)).daysInARow)
        assertEquals("a day that has not come waits", 1, stats.numbers(newYear.minusDays(1)).daysInARow)
    }

    @Test
    fun thePageShowsFourWeeksThenEightThenTwelve() {
        for ((ago, days) in listOf(0L to 28, 27L to 28, 28L to 56, 55L to 56, 56L to 84, 400L to 84)) {
            assertEquals("$ago days ago", days, said(newYear.minusDays(ago) to 7).numbers(newYear).days.size)
        }
        assertEquals(28, RambleStats().numbers(newYear).days.size)
    }

    @Test
    fun aFileWithCountersNobodyShowsAnyMoreStillOpens() {
        val file = File(tmp.root, "old.json")
        file.writeText(
            """{"total_words": 12, "total_speaking_seconds": 6.0, "total_takes": 1, "noisy_rescues": 3,
                "longest_streak_days": 5, "daily_activity": [{"day": 20270101, "words": 12, "takes": 1}]}""",
        )
        assertEquals(said(newYear to 12).copy(totalSpeakingSeconds = 6.0), RambleStatsStore(file).stats.value)
    }
}
