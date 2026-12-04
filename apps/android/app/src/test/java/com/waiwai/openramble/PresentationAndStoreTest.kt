package com.waiwai.openramble

import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.Skyline
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeGrouping
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.WordsSize
import com.waiwai.openramble.model.WritingLine
import com.waiwai.openramble.system.WavFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
    fun downloadPaceComputesEtaAndDetectsStall() {
        val pace = DownloadPace(stallAfterMs = 10_000L)
        pace.note(0L, 0L)
        pace.note(20_000_000L, 4_000L) // 5 MB/s
        assertEquals("less than a minute left", pace.left(total = 100_000_000L, nowMs = 4_000L))
        assertEquals("about 2 min left", pace.left(total = 620_000_000L, nowMs = 4_000L))
        assertFalse(pace.isStalled(nowMs = 13_000L))
        assertTrue(pace.isStalled(nowMs = 14_500L))
        assertEquals("213 of 486 MB", DownloadPace.sizes(213_000_000L, 486_280_032L))
    }

    @Test
    fun wordsSizeAndWritingLineAndDurationFormat() {
        assertEquals(WordsSize.LARGE, WordsSize.forText("Short take."))
        assertEquals(WordsSize.MEDIUM, WordsSize.forText("a".repeat(200)))
        assertEquals(WordsSize.SMALL, WordsSize.forText("a".repeat(700)))
        assertEquals("writing", WritingLine.label(null))
        assertEquals("writing · 42%", WritingLine.label(0.42f))
        assertEquals("0:05", TimeFormatting.duration(5.2))
        assertEquals("1:02:03", TimeFormatting.duration(3723.0))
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
        val groups = TakeGrouping.groupByDay(listOf(tToday, tYesterday), today = today, zone = zone)
        assertEquals(listOf("today", "yesterday"), groups.map { it.title })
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

        reopened.delete("t1")
        assertFalse(wav.exists())
        assertEquals(0, reopened.takes.value.size)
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
}
