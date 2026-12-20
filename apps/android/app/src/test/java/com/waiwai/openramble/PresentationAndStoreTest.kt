package com.waiwai.openramble

import com.waiwai.openramble.model.DayLabel
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.SettingsState
import com.waiwai.openramble.model.Skyline
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeFailure
import com.waiwai.openramble.model.TakeGrouping
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.WordsSize
import com.waiwai.openramble.model.WritingLine
import com.waiwai.openramble.system.WavFile
import com.waiwai.openramble.ui.components.voiceBarHeight
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.LocalDate
import java.time.ZoneOffset

class PresentationAndStoreTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @Test
    fun skylineRisesImmediatelyAndHoldsBeforeFalling() {
        val skyline = Skyline(reduceMotion = false, holdMs = 180L)
        val loud = FloatArray(20) { 0.9f }
        val quiet = FloatArray(20) { 0.01f }

        val risen = skyline.hear(loud, nowMs = 1000L)
        assertEquals(List(5) { 5 }, risen)

        // Within hold window: columns stay elevated
        val held = skyline.hear(quiet, nowMs = 1100L)
        assertEquals(List(5) { 5 }, held)

        // Past hold window: columns return to 1
        val settled = skyline.hear(quiet, nowMs = 1250L)
        assertEquals(List(5) { 1 }, settled)
    }

    @Test
    fun threeVoiceBarsKeepTheCentreAndPeaksAtEitherEnd() {
        fun bars(vararg samples: Int) = (0..2).map { voiceBarHeight(samples.toList(), it) }
        assertEquals(listOf(2f, 2f, 2f), bars())
        assertEquals(listOf(8f, 2f, 8f), bars(5, 1, 1, 1, 5))
        assertEquals(listOf(5f, 8f, 3.5f), bars(1, 3, 5, 2, 1))
        assertEquals(listOf(2f, 8f, 2f), bars(0, -1, 9))
    }

    @Test
    fun downloadPaceComputesEtaAndDetectsStall() {
        val pace = DownloadPace(stallAfterMs = 10_000L)
        pace.note(0L, 0L)
        pace.note(20_000_000L, 4_000L) // 5 MB/s
        assertEquals(0, pace.minutesLeft(total = 100_000_000L, nowMs = 4_000L))
        assertEquals(2, pace.minutesLeft(total = 620_000_000L, nowMs = 4_000L))
        assertNull(DownloadPace().minutesLeft(total = 620_000_000L, nowMs = 4_000L))
        assertFalse(pace.isStalled(nowMs = 13_000L))
        assertTrue(pace.isStalled(nowMs = 14_500L))
        assertEquals(213, DownloadPace.megabytesReceived(213_900_000L))
        assertEquals(486, DownloadPace.megabytes(486_280_032L))
    }

    @Test
    fun wordsSizeAndWritingLineAndDurationFormat() {
        assertEquals(WordsSize.LARGE, WordsSize.forText("Short take."))
        assertEquals(WordsSize.MEDIUM, WordsSize.forText("a".repeat(200)))
        assertEquals(WordsSize.SMALL, WordsSize.forText("a".repeat(700)))
        assertNull(WritingLine.percent(null))
        assertNull(WritingLine.percent(0f))
        assertEquals(42, WritingLine.percent(0.42f))
        assertEquals(99, WritingLine.percent(1f))
        assertEquals("0:05", TimeFormatting.duration(5.2))
        assertEquals("1:02:03", TimeFormatting.duration(3723.0))
    }

    @Test
    fun historySearchDoesNotMatchSpeechLeftOutByVoiceLock() {
        val spoken = Take(text = "Blue notebook", state = TakeState.WRITTEN)
        val hidden = spoken.copy(text = "Green notebook", voiceLockSuppressed = true)
        val history = listOf(spoken, hidden)
        assertEquals(history, TakeGrouping.filter(history, " "))
        assertEquals(listOf(spoken), TakeGrouping.filter(history, "notebook"))
        assertTrue(TakeGrouping.filter(history, "green").isEmpty())
    }

    @Test
    fun takeGroupingAndSearch() {
        val zone = ZoneOffset.UTC
        val today = LocalDate.of(2026, 12, 4)
        val tToday = Take(
            createdAtMs = today.atTime(10, 0).toInstant(zone).toEpochMilli(),
            text = "Buy oat milk",
            state = TakeState.WRITTEN,
        )
        val tYesterday = Take(
            createdAtMs = today.minusDays(1).atTime(10, 0).toInstant(zone).toEpochMilli(),
            text = "Ship Android app",
            state = TakeState.WRITTEN,
        )
        fun takeOn(date: LocalDate) = Take(
            createdAtMs = date.atTime(10, 0).toInstant(zone).toEpochMilli(),
            text = "Earlier",
            state = TakeState.WRITTEN,
        )
        val takes = listOf(
            tToday,
            tYesterday,
            takeOn(today.minusDays(3)),
            takeOn(today.minusDays(6)),
            takeOn(LocalDate.of(2026, 11, 2)),
            takeOn(LocalDate.of(2025, 12, 31)),
        )
        // The headings are kinds and dates; their words come from the app's language when drawn.
        val groups = TakeGrouping.groupByDay(takes, today = today, zone = zone)
        assertEquals(
            listOf(
                DayLabel.Today,
                DayLabel.Yesterday,
                DayLabel.ThisWeek,
                DayLabel.OnDate(LocalDate.of(2026, 11, 2), withYear = false),
                DayLabel.OnDate(LocalDate.of(2025, 12, 31), withYear = true),
            ),
            groups.map { it.label },
        )
        assertEquals(2, groups[2].takes.size)
        assertEquals(1, TakeGrouping.filter(listOf(tToday, tYesterday), "android ship").size)
    }

    @Test
    fun takeStoreRecoversInterruptedTakesAndDeletesAudio() {
        val dir = File(tmp.root, "takes")
        val store = TakeStore(dir)
        val wav = store.newAudioFile("t1")
        WavFile.writePcm16(wav, ShortArray(1600) { 1000 })
        store.add(Take(id = "t1", audioFileName = wav.name, state = TakeState.WRITING))

        val reopened = TakeStore(dir)
        assertEquals(TakeState.FAILED, reopened.take("t1")?.state)
        assertEquals(TakeFailure.INTERRUPTED, reopened.take("t1")?.failure)

        reopened.delete("t1")
        assertFalse(wav.exists())
        assertEquals(0, reopened.takes.value.size)
    }

    @Test
    fun aTakeFailedBeforeFailuresHadKindsStillOpens() {
        val dir = File(tmp.root, "old").apply { mkdirs() }
        File(dir, "takes.json").writeText(
            """[{"id": "old", "state": "FAILED", "errorDetail": "Writing was interrupted."}]""",
        )
        val take = TakeStore(dir).take("old")
        assertEquals(TakeState.FAILED, take?.state)
        assertNull(take?.failure)
    }

    @Test
    fun wavFileRoundTripsPcm16() {
        val file = File(tmp.root, "sample.wav")
        val input = FloatArray(320) { i -> kotlin.math.sin(i * 0.1).toFloat() * 0.5f }
        WavFile.writeFloats(file, input)
        val read = WavFile.readAsFloats(file)
        assertEquals(input.size, read.size)
        for (i in input.indices) {
            assertEquals(input[i], read[i], 0.001f)
        }
    }

    @Test
    fun takeStorePruneOlderThanRemovesExpiredEntriesAndAudio() {
        val dir = File(tmp.root, "prune")
        val store = TakeStore(dir)
        val oldWav = store.newAudioFile("old").apply { writeText("old") }
        val freshWav = store.newAudioFile("fresh").apply { writeText("fresh") }
        val now = 200_000_000L
        store.add(Take(id = "old", createdAtMs = now - 90_000_000L, text = "Old", audioFileName = oldWav.name, state = TakeState.WRITTEN))
        store.add(Take(id = "fresh", createdAtMs = now - 10_000L, text = "Fresh", audioFileName = freshWav.name, state = TakeState.WRITTEN))

        store.pruneOlderThan(86_400_000L, nowMs = now)

        assertEquals(listOf("fresh"), store.takes.value.map { it.id })
        assertFalse(oldWav.exists())
        assertTrue(freshWav.exists())
    }

    @Test
    fun settingsDefaultsStartClean() {
        val defaults = SettingsState()
        assertFalse(defaults.coverHistoryText)
        assertTrue(defaults.showWordsWhileTalking)
        assertFalse(defaults.showRecentDictationsOnKeyboard)
        assertEquals(KeepDictations.FOREVER, defaults.keepDictations)
        assertEquals(KeepDictations.DAYS_7, KeepDictations.fromKey("7d"))
        assertEquals(KeepDictations.NEVER, KeepDictations.fromKey("never"))
    }
}
