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
import org.junit.Test
import java.io.File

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

    private companion object {
        const val CLOSE = 0.0005
    }
}
