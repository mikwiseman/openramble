package com.waiwai.openramble

import com.waiwai.openramble.model.DailyActivity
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
            stats.with(words, 30.0, RambleStats.numberOf(day))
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
    fun aYoungHistoryBeginsWithItsFirstMonth() {
        val today = LocalDate.of(2026, 12, 23)
        val days = said(LocalDate.of(2026, 10, 14) to 40, today to 12, today to 3).year(today)
        assertEquals("31 days, 30 and 23", 84, days.size)
        assertEquals(DailyActivity(20261001, words = 0, takes = 0), days.first())
        assertEquals(DailyActivity(20261014, words = 40, takes = 1), days[13])
        assertEquals(DailyActivity(20261223, words = 15, takes = 2), days.last())
        assertEquals("every day once, in its order", days.map { it.day }.distinct().sorted(), days.map { it.day })
    }

    @Test
    fun aLongHistoryShowsItsLastTwelveMonths() {
        val today = LocalDate.of(2026, 12, 31)
        val stats = said(LocalDate.of(2023, 12, 5) to 9, LocalDate.of(2025, 12, 31) to 8, LocalDate.of(2026, 3, 2) to 7)
        val days = stats.year(today)
        assertEquals("the quiet months at its beginning are there too", 20260101, days.first().day)
        assertEquals(365, days.size)
        assertEquals(7L, days.sumOf { it.words })
        assertEquals("a leap year has a day more", 366, said(LocalDate.of(2023, 6, 5) to 9, LocalDate.of(2024, 6, 5) to 9).year(LocalDate.of(2024, 12, 31)).size)
    }

    @Test
    fun onNewYearsDayThePictureHasOneDayOfTheNewMonth() {
        val days = said(newYear.minusYears(1) to 5, newYear to 6).year(newYear)
        assertEquals(20260201, days.first().day)
        assertEquals(DailyActivity(20270101, words = 6, takes = 1), days.last())
        assertEquals(listOf(DailyActivity(20270101, words = 6, takes = 1)), said(newYear to 6).year(newYear))
    }

    @Test
    fun withNothingSaidThereIsNoPicture() {
        assertEquals(emptyList<DailyActivity>(), RambleStats().year(newYear))
        assertEquals("a dictation without a word", emptyList<DailyActivity>(), said(newYear to 0).year(newYear))
        assertEquals("not in these twelve months", emptyList<DailyActivity>(), said(newYear.minusYears(2) to 6).year(newYear))
    }

    @Test
    fun aDayThatHasNotComeIsNotInThePicture() {
        val stats = said(newYear.minusDays(3) to 6, newYear.plusDays(40) to 900)
        val days = stats.year(newYear)
        assertEquals(20261201 to 20270101, days.first().day to days.last().day)
        assertEquals(6L, days.sumOf { it.words })
        assertEquals(emptyList<DailyActivity>(), said(newYear.plusDays(1) to 900).year(newYear))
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
