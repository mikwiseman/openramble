package com.waiwai.openramble

import com.waiwai.openramble.model.DailyActivity
import com.waiwai.openramble.model.Line
import com.waiwai.openramble.model.ReedShape
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.model.gusts
import com.waiwai.openramble.model.plantLine
import com.waiwai.openramble.model.plantYear
import com.waiwai.openramble.model.reedsIn
import com.waiwai.openramble.model.windOf
import com.waiwai.openramble.system.WavFile
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.LocalDate
import java.util.concurrent.CancellationException
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

/** The line of a dictation and the picture of a year are the ones that `design/motion/golden.mjs` wrote down. */
class LineTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val golden = Json.parseToJsonElement(File("../../../design/motion/golden.json").readText()).jsonObject
    private val line = golden.getValue("line").jsonObject

    private fun JsonObject.number(name: String) = getValue(name).jsonPrimitive.double
    private fun JsonObject.numbers(name: String) = getValue(name).jsonArray.map { it.jsonPrimitive.double }
    private fun JsonObject.objects(name: String) = getValue(name).jsonArray.map { it.jsonObject }

    private val ReedShape.spots get() = listOf(footX, footY, bellyX, bellyY, tipX, tipY)

    private fun same(what: String, theirs: List<Double>, mine: List<Double>) {
        assertEquals("$what: how many", theirs.size, mine.size)
        theirs.zip(mine).forEach { (one, other) -> assertEquals(what, one, other, CLOSE) }
    }

    /** The made-up sound of the golden file, written as the app writes its own. */
    private fun madeUp(): File = tmp.newFile("made-up.wav").also { file ->
        val sound = line.getValue("sound").jsonObject
        val part = sound.getValue("part").jsonPrimitive.int
        val loud = sound.getValue("loud").jsonArray.map { it.jsonPrimitive.int }
        WavFile.writePcm16(file, ShortArray(loud.size * part) { at -> (((at * 37) % 201 - 100) * loud[at / part]).toShort() })
    }

    @Test
    fun aRecordingLeavesAsManyReedsAsOnTheOtherPlatforms() {
        for (one in line.objects("counts")) {
            assertEquals(one.getValue("reeds").jsonPrimitive.int, reedsIn(one.number("seconds")))
        }
    }

    @Test
    fun theWindOfASoundIsTheOneTheOtherPlatformsMeasure() {
        same("wind", line.numbers("wind"), windOf(madeUp()))
    }

    @Test
    fun everyReedOfTheLineStandsWhereItDoesOnTheOtherPlatforms() {
        fun drawn(what: String, recorded: List<JsonObject>, planted: Line) {
            assertEquals("$what: how many", recorded.size, planted.reeds.size)
            recorded.forEachIndexed { at, reed ->
                val shape = planted.stand(at)
                same("$what $at", reed.numbers("stand"), shape.spots)
                same("$what $at", listOf(reed.number("width"), reed.number("ink")), listOf(shape.thick, shape.ink))
            }
        }
        val wide = plantLine(line.numbers("wind"))
        val narrow = line.getValue("narrow").jsonObject
        drawn("wide", line.objects("reeds"), wide)
        drawn("narrow", narrow.objects("reeds"), plantLine(line.numbers("wind"), room = narrow.number("room")))

        val moving = line.getValue("moving").jsonObject
        moving.getValue("stand").jsonArray.forEachIndexed { at, spots ->
            val shape = wide.stand(at, played = moving.number("played"), grown = moving.number("grown"))
            same("moving $at", spots.jsonArray.map { it.jsonPrimitive.double }, shape.spots)
        }
    }

    @Test
    fun whatWasHeardIsDarkAndTheGustIsWhereItPlays() {
        val planted = plantLine(PHRASES)
        fun moved(at: Int) = planted.stand(at, played = 0.5).tipX - planted.stand(at).tipX
        assertTrue(moved(18) > 0.2)
        assertTrue(abs(moved(2)) < 1e-6 && abs(moved(34)) < 1e-6)
        assertEquals(planted.reeds[17].ink, planted.stand(17, played = 0.5).ink, 0.0)
        assertEquals(planted.reeds[18].ink * 0.36, planted.stand(18, played = 0.5).ink, 1e-9)

        val still = planted.stand(18, played = 0.5, grown = 0.1, isStill = true)
        same("without animations no reed moves", planted.stand(18).spots, still.spots)
        assertEquals("but what was heard is dark", planted.reeds[18].ink * 0.36, still.ink, 1e-9)
    }

    @Test
    fun noReedLeavesTheRow() {
        for ((room, gap) in listOf(1000.0 to 3.0, 60.0 to 3.0, 90.0 to 2.4, 1000.0 to 4.5)) {
            val planted = plantLine(PHRASES, room = room, gap = gap)
            assertTrue(planted.width <= room)
            for (at in planted.reeds.indices) assertTrue("reed $at", planted.stand(at).tipY in 0.0..planted.height)
        }
    }

    @Test
    fun aQuietMicrophoneLeavesTheSameLineAndSilenceAndAFanLeaveNone() {
        gusts(PHRASES).zip(gusts(PHRASES.map { it + 80 })).forEach { (near, far) -> assertEquals(near, far, 1e-9) }
        assertEquals(0.0, gusts(List(40) { 255.0 }).max(), 0.0)
        assertTrue(gusts(List(40) { 80.0 + it % 2 }).max() < 0.3)
    }

    @Test
    fun aFileThatIsNoRecordingLeavesNoLine() {
        val nothing = emptyList<Double>()
        assertEquals("deleted meanwhile", nothing, windOf(File(tmp.root, "gone.wav")))
        assertEquals(nothing, windOf(tmp.newFile("empty.wav")))
        assertEquals(nothing, windOf(tmp.newFile("notes.wav").apply { writeText("This is not a sound, and says so in many words. ".repeat(9)) }))
        assertEquals("only a header", nothing, windOf(tmp.newFile("silent.wav").also { WavFile.writePcm16(it, ShortArray(0)) }))
        assertEquals("shorter than its line", nothing, windOf(tmp.newFile("click.wav").also { WavFile.writePcm16(it, ShortArray(5) { 900 }) }))
    }

    @Test
    fun aPageCanAskForMoreReedsAndARowThatLeftTheScreenForNoMore() {
        assertEquals(80, windOf(madeUp(), reeds = 80..120).size)
        assertEquals(20, windOf(File(tmp.root, "made-up.wav"), reeds = 12..20).size)
        var asked = 0
        val left = runCatching {
            windOf(File(tmp.root, "made-up.wav")) { if (++asked == 3) throw CancellationException() }
        }
        assertTrue(left.exceptionOrNull() is CancellationException)
        assertEquals(3, asked)
    }

    @Test
    fun theYearIsThePageOfTheOtherPlatforms() {
        val recorded = golden.getValue("year").jsonObject
        val days = recorded.objects("days").map {
            DailyActivity(it.getValue("day").jsonPrimitive.int, it.getValue("words").jsonPrimitive.long, it.getValue("takes").jsonPrimitive.int)
        }
        val year = plantYear(days)
        fun close(what: String, theirs: Double, mine: Double) = assertEquals(what, theirs, mine, 0.005)
        close("left", recorded.number("left"), year.left)
        close("right", recorded.number("right"), year.right)
        close("base", recorded.number("base"), year.base)
        val sun = recorded.getValue("sun").jsonObject
        val mine = checkNotNull(year.sun)
        listOf("x" to mine.x, "y" to mine.y, "radius" to mine.radius, "turn" to mine.turn)
            .forEach { (what, value) -> close("sun $what", sun.number(what), value) }
        assertEquals(recorded.objects("reeds").size, year.reeds.size)
        recorded.objects("reeds").zip(year.reeds).forEachIndexed { at, (reed, grown) ->
            listOf(
                "x" to grown.x, "y" to grown.y, "length" to grown.length, "lean" to grown.lean,
                "width" to grown.width, "ink" to grown.ink, "turn" to grown.turn,
            ).forEach { (what, value) -> close("day $at $what", reed.number(what), value) }
        }
    }

    /** Every day of the first [months] of 2026: the 20th is the best, and on Sundays nothing is said. */
    private fun days(months: Long): List<DailyActivity> {
        val first = LocalDate.of(2026, 1, 1)
        return List((first.plusMonths(months).toEpochDay() - first.toEpochDay()).toInt()) { at ->
            val date = first.plusDays(at.toLong())
            val takes = if (date.dayOfWeek.value == 7) 0 else 1 + at * 7 % 9
            DailyActivity(
                day = date.year * 10_000 + date.monthValue * 100 + date.dayOfMonth,
                words = if (at == 19) 4000L else takes * (12L + at * 37 % 90),
                takes = takes,
            )
        }
    }

    @Test
    fun everyDayHasItsReedOnTheLineOfItsMonthAndNothingLeavesThePage() {
        for (months in listOf(1L, 2L, 7L, 12L)) {
            val days = days(months)
            val year = plantYear(days)
            val sun = checkNotNull(year.sun)
            assertEquals(days.size, year.reeds.size)
            assertEquals(months.toInt(), year.reeds.distinctBy { it.y }.size)
            assertEquals("the sun is with the best day", year.reeds[19].turn, sun.turn, 0.0)
            assertTrue(sun.x + sun.radius < year.width && sun.y - sun.radius > 0)
            for (reed in year.reeds) {
                assertTrue(reed.x > 0 && reed.x + sin(reed.lean) * reed.length < year.width && reed.y - cos(reed.lean) * reed.length > 0)
                assertTrue("the words under it stay free", reed.y < year.base - year.height * 0.03)
            }
        }
        assertEquals("without a word there is no sun", null, plantYear(days(2).map { it.copy(words = 0, takes = 0) }).sun)
    }

    @Test
    fun aYearThatBothMonthsShareIsSaidOnce() {
        assertEquals("янв. – дек. 2026 г.", Wording.yearOnce("янв. 2026 г. – дек. 2026 г.", 2026))
        assertEquals("янв. — дек. 2026 г.", Wording.yearOnce("янв. 2026 г. — дек. 2026 г.", 2026))
        assertEquals("tammi–joulu 2026", Wording.yearOnce("tammi 2026–joulu 2026", 2026))
        for (right in listOf("Jan – Dec 2026", "Dec 2025 – Nov 2026", "дек. 2025 г. – нояб. 2026 г.", "2026-01 – 2026-12", "2026. jan.–dec.")) {
            assertEquals(right, Wording.yearOnce(right, 2026))
        }
    }

    private companion object {
        const val CLOSE = 0.0005

        /** A quiet phrase, a pause and a loud phrase, in half decibels below full scale. */
        val PHRASES = List(12) { 70.0 } + List(9) { 140.0 } + List(15) { 36.0 }
    }
}
