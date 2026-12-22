package com.waiwai.openramble

import com.waiwai.openramble.model.ReedField
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

/** The animation moves by the numbers that `design/motion/golden.mjs` wrote down. */
class ReedsTest {
    private val golden = Json.parseToJsonElement(File("../../../design/motion/golden.json").readText()).jsonObject

    private fun JsonObject.number(name: String) = getValue(name).jsonPrimitive.double

    @Test
    fun everyFieldGrowsAndMovesLikeTheOneOfTheOtherPlatforms() {
        val frame = golden.number("frame")
        golden.getValue("fields").jsonObject.forEach { (name, element) ->
            val recorded = element.jsonObject
            val width = recorded.number("width")
            val height = recorded.number("height")
            val seed = recorded.number("seed").toInt()
            val field = if (name == "days") {
                ReedField.plantDays(recorded.getValue("words").jsonArray.map { it.jsonPrimitive.long }, width, height, seed)
            } else {
                ReedField.plant(width, height, ReedField.Size.valueOf(name.uppercase()), seed)
            }
            assertEquals("$name count", recorded.getValue("count").jsonPrimitive.int, field.reeds.size)
            val watched = recorded.getValue("watched").jsonArray.map { field.reeds[it.jsonPrimitive.int] }
            recorded.getValue("reeds").jsonArray.map { it.jsonObject }.zip(watched).forEach { (one, reed) ->
                fun same(what: String, value: Double) = assertEquals("$name $what", one.number(what), value, CLOSE)
                same("x", reed.x)
                same("across", reed.across)
                same("length", reed.length)
                same("width", reed.width)
                same("stiff", reed.stiff)
                same("own", reed.own)
                same("turn", reed.turn)
                same("depth", reed.depth.toDouble())
                assertEquals("$name ear", one.getValue("ear").jsonPrimitive.boolean, reed.ear)
                val place = one.getValue("place").jsonArray.map { it.jsonPrimitive.double }
                listOf(reed.place.x, reed.place.y, reed.place.length).zip(place).forEach { (mine, theirs) ->
                    assertEquals("$name place", theirs, mine, CLOSE)
                }
            }
            val parts = golden.getValue("script").jsonArray.map { it.jsonObject }
            val hand = recorded["hand"]?.jsonArray?.map { it.jsonObject }.orEmpty()
            parts.zip(recorded.getValue("states").jsonArray.map { it.jsonObject }).forEachIndexed { at, (part, state) ->
                hand.filter { it.getValue("part").jsonPrimitive.int == at }
                    .forEach { field.brush(it.number("x"), it.number("speed")) }
                val frames = Math.round(part.number("seconds") / frame).toInt()
                val phase = ReedField.Phase.valueOf(part.getValue("phase").jsonPrimitive.content.uppercase())
                val from = part.number("from")
                val to = part.number("to")
                repeat(frames) { field.step(frame, from + (to - from) * it / frames, phase) }
                fun same(what: String, value: Double) =
                    assertEquals("$name after part $at: $what", state.number(what), value, CLOSE)
                same("time", field.time)
                same("grown", field.grown)
                same("down", field.down)
                same("lying", field.lying)
                same("room", field.room)
                same("level", field.level)
                state.getValue("leans").jsonArray.map { it.jsonPrimitive.double }.zip(watched).forEach { (lean, reed) ->
                    assertEquals("$name after part $at: a lean", lean, reed.lean, CLOSE)
                }
            }
        }
    }

    private fun ReedField.goOn(seconds: Double, level: Double, phase: ReedField.Phase) =
        repeat((seconds * 60).toInt()) { step(1.0 / 60, level, phase) }

    private val ReedField.farthest get() = reeds.maxOf { abs(it.lean) }

    @Test
    fun aPageThatDoesNotRecordComesToRest() {
        val field = ReedField.plant(400.0, 300.0, ReedField.Size.STAGE, 7)
        field.goOn(2.0, 0.7, ReedField.Phase.LISTENING)
        assertTrue(field.isMoving(ReedField.Phase.LISTENING))
        assertTrue("the wind is still in the reeds", field.isMoving(ReedField.Phase.PAUSED))
        field.goOn(4.0, 0.0, ReedField.Phase.PAUSED)
        assertFalse(field.isMoving(ReedField.Phase.PAUSED))
        assertTrue("a recording that goes on moves again", field.isMoving(ReedField.Phase.LISTENING))
        field.goOn(2.0, 0.0, ReedField.Phase.WRITING)
        assertFalse(field.isMoving(ReedField.Phase.WRITING))
        field.goOn(2.0, 0.0, ReedField.Phase.RESTING)
        assertFalse(field.isMoving(ReedField.Phase.RESTING))
    }

    @Test
    fun aFieldOfAnotherSizeKeepsTheLeanOfItsReeds() {
        val field = ReedField.plant(400.0, 300.0, ReedField.Size.STAGE, 7)
        field.goOn(1.0, 0.8, ReedField.Phase.LISTENING)
        val wider = ReedField.plant(700.0, 300.0, ReedField.Size.STAGE, 7).also { it.goesOnFrom(field) }
        assertTrue(field.farthest > 0.4)
        assertEquals(field.farthest, wider.farthest, 0.05)
    }

    private companion object {
        const val CLOSE = 0.0005
    }
}
