package com.waiwai.openramble

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import com.waiwai.openramble.model.ReedField
import com.waiwai.openramble.ui.components.ReedMotion
import com.waiwai.openramble.ui.components.ReedPainter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/** What the reeds ask of a phone for every picture. */
class ReedPainterTest {
    /** Holds what it is told to draw. */
    private class Page : Canvas() {
        var calls = 0
        var paths = 0
        var layers = 0

        /** How much of a point is inked, over all of the page: the surface of what is drawn by how full it is. */
        var ink = 0.0

        override fun drawVertices(
            mode: VertexMode, vertexCount: Int, verts: FloatArray, vertOffset: Int, texs: FloatArray?, texOffset: Int,
            colors: IntArray?, colorOffset: Int, indices: ShortArray?, indexOffset: Int, indexCount: Int, paint: Paint,
        ) {
            calls++
            fun corner(at: Int) = indices!![at].toInt() and 0xFFFF
            for (at in 0 until indexCount step 3) {
                val (a, b, c) = List(3) { corner(at + it).also { corner -> assertTrue(corner * 2 < vertexCount) } }
                fun x(of: Int) = verts[of * 2].toDouble()
                fun y(of: Int) = verts[of * 2 + 1].toDouble()
                val surface = abs((x(b) - x(a)) * (y(c) - y(a)) - (x(c) - x(a)) * (y(b) - y(a))) / 2
                ink += surface * listOf(a, b, c).sumOf { colors!![it] ushr 24 } / 3 / 255
            }
        }

        override fun drawPath(path: Path, paint: Paint) {
            paths++
        }

        override fun saveLayer(left: Float, top: Float, right: Float, bottom: Float, paint: Paint?): Int = layers++
    }

    private fun page(field: ReedField, density: Float = 2.6f) =
        Page().also { ReedPainter(ink = 0xFF000000.toInt(), sun = null, sunHigh = 0, density = density).draw(it, field) }

    private fun ReedField.goOn(seconds: Double, level: Double, phase: ReedField.Phase) =
        repeat((seconds * 60).toInt()) { step(1.0 / 60, level, phase) }

    @Test
    fun aWholeFieldIsOneCall() {
        val field = ReedField.plant(411.0, 380.0, ReedField.Size.STAGE)
        for ((level, phase) in listOf(0.0 to ReedField.Phase.LISTENING, 0.9 to ReedField.Phase.LISTENING, 0.0 to ReedField.Phase.WRITING)) {
            field.goOn(0.5, level, phase)
            val page = page(field)
            assertEquals("$phase at $level", listOf(1, 0, 0), listOf(page.calls, page.paths, page.layers))
        }
        val bare = page(ReedField.plant(411.0, 380.0, ReedField.Size.STAGE))
        assertEquals("nothing has grown", 0, bare.calls)
    }

    @Test
    fun aFieldWiderThanOneCallHoldsIsDrawnInParts() {
        val field = ReedField.plant(9_000.0, 400.0, ReedField.Size.STAGE)
        field.goOn(1.0, 1.0, ReedField.Phase.LISTENING)
        assertTrue(page(field).calls > 1)
    }

    /** A blade is as wide as it is on the other platforms: full at the foot, thin at the tip, round at both ends. */
    @Test
    fun theReedsHaveTheInkOfTheirShape() {
        val words = List(28) { 1L + it * 40L % 77 }
        val field = ReedField.plantDays(words, 371.0, 180.0).also { it.standAtOnce() }
        // One reed carries an ear, which this does not measure.
        val best = field.reeds.indexOfFirst { it.ear }
        val expected = field.reeds.filterNot { it.ear }.sumOf { reed ->
            val steps = 1_000
            val blade = (0 until steps).sumOf {
                val t = (it + 0.5) / steps
                val wide = reed.width * ((1 - t) * (1 - t) + 2 * t * (1 - t) * 0.72 + t * t * 0.3)
                val long = reed.length * 2 * ((1 - t) * 0.56 + t * 0.44)
                wide * long / steps
            }
            val ends = Math.PI / 8 * reed.width * reed.width * (1 + 0.3 * 0.3)
            // Days that are not read out stand in 0.4 of their ink.
            (blade + ends) * 0.95 * if (reed === field.reeds.last()) 1.0 else 0.4
        }
        val without = ReedField.plantDays(words.mapIndexed { day, count -> if (day == best) 0L else count }, 371.0, 180.0)
        assertFalse("the ear has moved to another day", without.reeds[best].ear)

        val all = page(field, density = 20f).ink
        val ear = field.reeds[best].let { reed ->
            val long = 6 + reed.length * 0.045
            // The drop, and the blade under it.
            (Math.PI * long * reed.width * 0.85 + (reed.length - 1.65 * long) * reed.width * 0.78) * 0.95 * 0.4
        }
        assertEquals(expected + ear, all, all * 0.02)
    }

    @Test
    fun aReedThinnerThanAPixelIsPalerAndNotWider() {
        val field = ReedField.plant(411.0, 380.0, ReedField.Size.STAGE).also { it.standAtOnce() }
        assertEquals(page(field, density = 8f).ink, page(field, density = 0.75f).ink, page(field, density = 8f).ink * 0.06)
    }

    @Test
    fun withoutAnimationsTheFieldIsAtOnceWhatItWouldBecome() {
        val phases = listOf(
            ReedField.Phase.LISTENING, ReedField.Phase.PAUSED, ReedField.Phase.LISTENING, ReedField.Phase.WRITING, ReedField.Phase.RESTING,
        )
        val grown = ReedField.plant(400.0, 300.0, ReedField.Size.STAGE)
        val still = ReedField.plant(400.0, 300.0, ReedField.Size.STAGE)
        for (phase in phases) {
            grown.goOn(1.2, 0.0, phase)
            still.standAtOnce(phase)
            assertEquals("$phase", listOf(grown.grown, grown.down, grown.lying), listOf(still.grown, still.down, still.lying))
            assertTrue(still.reeds.all { it.lean == 0.0 })
        }
    }

    @Test
    fun aStillFieldWaitsBetweenPicturesAndABreathingOneToo() {
        fun motion() = ReedMotion(ReedField.Size.STAGE).apply {
            turnTo(ReedField.Phase.LISTENING)
            grow(400.0, 300.0)
        }
        val still = motion()
        assertTrue("the sun goes on to say how loud it is", still.move(16_000_000L, 0.8f, still = true))
        assertEquals(50L, still.rest)
        assertEquals(0.8, still.field!!.level, 1e-6)

        val moving = motion()
        var now = 0L
        repeat(60) {
            now += 16_666_667L
            moving.move(now, 0.8f, still = false)
        }
        assertEquals("a gust needs every frame", 0L, moving.rest)
        repeat(60 * 8) {
            now += 16_666_667L
            moving.move(now, 0f, still = false)
        }
        assertEquals("a breath does not", 50L, moving.rest)
    }

    @Test
    fun reedsOfOneWordShareItsInk() {
        val field = ReedField.plant(411.0, 380.0, ReedField.Size.STAGE)
        field.goOn(0.5, 0.0, ReedField.Phase.LISTENING)
        field.goOn(1.0, 0.0, ReedField.Phase.WRITING)
        // Three rows lie on each other in a tenth of the ink each.
        val words = field.reeds.distinctBy { it.depth to it.place }.sumOf { reed ->
            (reed.place.length * 5 + Math.PI * 2.5 * 2.5) * 0.1
        }
        val page = page(field)
        assertEquals(words, page.ink, words * 0.03)
    }
}
