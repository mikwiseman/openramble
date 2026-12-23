package com.waiwai.openramble.ui.components

import android.animation.ValueAnimator
import android.graphics.Canvas
import android.graphics.ComposeShader
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.RadialGradient
import android.graphics.Shader
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.LayoutDirection
import com.waiwai.openramble.model.ReedField
import com.waiwai.openramble.model.ReedShape
import com.waiwai.openramble.model.shape
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPalette
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import kotlinx.coroutines.delay
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/** Moves a field with the frames of the screen, and only while there is something to see. */
class ReedMotion(private val size: ReedField.Size, private val seed: Int = 7) {
    var field: ReedField? = null
        private set
    private var phase = ReedField.Phase.RESTING
    private var last = 0L
    private var stands = false

    /** The field for this many points, a new one when a recording starts. */
    fun grow(width: Double, height: Double) {
        if (width <= 0 || height <= 0) return
        val known = field
        if (known == null || known.width != width || known.height != height) {
            field = ReedField.plant(width, height, size, seed).also { next -> known?.let(next::goesOnFrom) }
        }
    }

    fun turnTo(next: ReedField.Phase) {
        // The last field is gone: a new recording starts from bare ground.
        if (phase == ReedField.Phase.RESTING && next != phase) {
            field = field?.let { ReedField.plant(it.width, it.height, size, seed) }
        }
        // A field that had come to rest goes on from now, not from when it stopped.
        if (next != phase) last = 0L
        phase = next
    }

    /** True while there is more to come. */
    fun move(nanos: Long, level: Float, still: Boolean): Boolean {
        val field = field ?: return phase != ReedField.Phase.RESTING
        stands = still
        if (still) {
            // Without animations the reeds stand, and only the sun says how loud it is.
            field.standAtOnce(phase)
            field.level = if (phase == ReedField.Phase.LISTENING) level.toDouble() else 0.0
        } else {
            field.step(if (last == 0L) 0.0 else (nanos - last) / 1e9, level.toDouble(), phase)
        }
        last = nanos
        return field.isMoving(phase)
    }

    /**
     * How long the next picture can wait: while no voice is heard the reeds only
     * breathe, too slowly to need every frame of the screen. Without animations
     * only the sun changes, and no faster than the loudness comes.
     */
    val rest: Long get() = if (stands || this.field?.isBreathing(phase) == true) 50 else 0

    /** Nothing stands on the ground, and nothing is about to grow. */
    val isBare: Boolean get() = phase == ReedField.Phase.RESTING && (this.field?.grown ?: 0.0) == 0.0
}

/**
 * Paints a field. One brush for the page and for the voice keyboard.
 *
 * All reeds are one list of triangles and one call to the graphics chip. As paths they were filled by the processor,
 * into a picture as wide as the field for every shade of ink: 5 to 9 MB of them for every frame.
 */
class ReedPainter(private val ink: Int, private val sun: Int?, private val sunHigh: Int, private val density: Float) {
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val mesh = ReedMesh(density)
    private val shape = ReedShape()
    private var mist: Shader? = null
    private var mistHeight = 0.0
    private var mistDeep = -1.0

    fun draw(canvas: Canvas, field: ReedField) {
        val stage = field.size == ReedField.Size.STAGE
        val restore = canvas.save()
        canvas.scale(density, density)
        // The glow of a loud voice reaches over the field.
        if (stage) canvas.clipRect(0f, -(field.height * SKY).toFloat(), field.width.toFloat(), field.height.toFloat())
        val mist = if (stage && field.lying < 1) mist(field) else null
        if (stage && sun != null) sun(canvas, field, sun, mist)
        // The far row is painted before the near one.
        for (reed in field.reeds) {
            val shape = field.shape(reed, shape) ?: continue
            // Reeds that have come together as one word share its ink, or it would be as dark as there are reeds in it.
            val shade = ink.faded(shape.ink * ReedField.mix(1.0, 1.0 / reed.sharing, shape.lying.pow(3)))
            if (shade ushr 24 == 0) continue
            if (mesh.isFull) mesh.paint(canvas, mist)
            mesh.reed(shape, shade, ear = if (shape.lying == 0.0 && reed.ear) reed else null)
        }
        mesh.paint(canvas, mist)
        canvas.restoreToCount(restore)
    }

    /** The feet of the reeds are lost in mist, so the field has no hard edge: what is left of a colour, from top to bottom. */
    private fun mist(field: ReedField): Shader? {
        val deep = 1 - ReedField.ease(field.lying)
        if (field.height != mistHeight || deep != mistDeep) {
            mistHeight = field.height
            mistDeep = deep
            mist = LinearGradient(
                0f, (field.height * 0.72).toFloat(), 0f, field.height.toFloat(), WHITE, WHITE.faded(1 - deep), Shader.TileMode.CLAMP,
            )
        }
        return mist
    }

    /** The sun is the recording light: up while the microphone is open. */
    private fun sun(canvas: Canvas, field: ReedField, sun: Int, mist: Shader?) {
        val up = ReedField.ease(field.grown) * (1 - ReedField.ease(field.down))
        if (up <= 0) return
        val radius = (min(field.width * 0.8, field.height) * 0.145 * (1 + field.level * 0.06)).toFloat()
        val x = (field.width / 2).toFloat()
        val y = ReedField.mix(field.height * 0.86, field.height * 0.4, up).toFloat()
        val reach = radius * (2.3f + field.level.toFloat() * 1.5f)
        val glow = sunHigh.faded((0.16 + 0.14 * field.level) * up)
        brush.shader = RadialGradient(
            x, y, reach, intArrayOf(glow, glow, sunHigh.faded(0.0)), floatArrayOf(0f, radius * 0.7f / reach, 1f), Shader.TileMode.CLAMP,
        ).under(mist)
        canvas.drawCircle(x, y, reach, brush)
        brush.shader = LinearGradient(x, y - radius, x, y + radius, sunHigh.faded(up), sun.faded(up), Shader.TileMode.CLAMP).under(mist)
        canvas.drawCircle(x, y, radius, brush)
    }

    private fun Shader.under(mist: Shader?): Shader = if (mist == null) this else ComposeShader(this, mist, PorterDuff.Mode.DST_IN)

    private companion object {
        /** A loud voice lights this much of the field's height above it too. */
        const val SKY = 0.19
    }
}

private const val WHITE = 0xFFFFFFFF.toInt()

/** The reeds as triangles with soft edges. Its lists are kept from one picture to the next. */
private class ReedMesh(private val density: Float) {
    private val brush = Paint().apply { color = WHITE }
    private var points = FloatArray(16_384)
    private var colours = IntArray(points.size / 2)
    private var corners = ShortArray(points.size / 2 * 5)
    private var count = 0
    private var ends = 0

    /** An edge goes from full to nothing over one pixel, half of it on each side. */
    private val soft = 0.5 / density

    /** A corner is a number of 16 bits, so a very wide field is painted in parts. */
    val isFull: Boolean get() = count > 0xFFFF - 4 * 64

    fun paint(canvas: Canvas, mist: Shader?) {
        if (ends > 0) {
            brush.shader = mist
            canvas.drawVertices(
                Canvas.VertexMode.TRIANGLES, count * 2, points, 0, if (mist == null) null else points, 0, colours, 0, corners, 0, ends, brush,
            )
        }
        count = 0
        ends = 0
    }

    /** One reed: widest at the foot, thin at the tip, and round at both ends. Some carry a seed head, the [ear]. */
    fun reed(shape: ReedShape, shade: Int, ear: ReedField.Reed?) = with(shape) {
        val lowLong = hypot(bellyX - footX, bellyY - footY)
        val highLong = hypot(tipX - bellyX, tipY - bellyY)
        if (lowLong == 0.0 || highLong == 0.0) return
        // What points to the side at the foot, at the tip, and between them.
        val lowX = (footY - bellyY) / lowLong
        val lowY = (bellyX - footX) / lowLong
        val highX = (bellyY - tipY) / highLong
        val highY = (tipX - bellyX) / highLong
        val both = hypot(lowX + highX, lowY + highY)
        if (both == 0.0) return
        val half = thick / 2
        val point = half * taper
        val waistX = (lowX + highX) / both * half * ReedField.mix(taper, 1.0, 0.6)
        val waistY = (lowY + highY) / both * half * ReedField.mix(taper, 1.0, 0.6)

        val long = if (ear == null) 0.0 else (6 + ear.length * 0.045) * grown
        // The ear covers the tip, and the blade ends where it begins: twice the ink would show it through the ear.
        val until = 1 - (long * 0.815 / highLong).coerceAtMost(0.8)
        // As many straight pieces as it takes for the eye to see a curve.
        val bend = hypot(footX - 2 * bellyX + tipX, footY - 2 * bellyY + tipY) * density
        val pieces = ceil(sqrt(bend / 0.6)).toInt().coerceIn(1, 24)

        var first = true
        if (half > soft) {
            for (at in ROUND.lastIndex downTo 0) {
                end(footX, footY, lowX, lowY, half, -ROUND[at], shade, first)
                first = false
            }
        }
        for (piece in 0..pieces) {
            val to = until * piece / pieces
            val a = (1 - to) * (1 - to)
            val b = 2 * to * (1 - to)
            val c = to * to
            val sideX = a * lowX * half + b * waistX + c * highX * point
            val sideY = a * lowY * half + b * waistY + c * highY * point
            val wide = hypot(sideX, sideY)
            cut(
                a * footX + b * bellyX + c * tipX, a * footY + b * bellyY + c * tipY,
                sideX / wide, sideY / wide, wide, 0.0, shade, first,
            )
            first = false
        }
        if (ear != null) {
            ear(tipX, tipY, highX, highY, long, ear.width * 0.85, shade)
        } else if (point > soft) {
            for (at in ROUND) end(tipX, tipY, highX, highY, point, at, shade, false)
        }
    }

    /** A round end, cut where its edge looks [lift] ahead. */
    private fun end(x: Double, y: Double, sideX: Double, sideY: Double, radius: Double, lift: Double, shade: Int, first: Boolean) =
        cut(x + sideY * radius * lift, y - sideX * radius * lift, sideX, sideY, radius * sqrt(1 - lift * lift), lift, shade, first)

    /** The seed head on some of the reeds: a slim drop that ends at the tip. */
    private fun ear(tipX: Double, tipY: Double, sideX: Double, sideY: Double, long: Double, wide: Double, shade: Int) {
        for (at in -EAR..EAR) {
            val along = sin(at * PI / 2 / EAR)
            val out = sqrt(1 - along * along)
            val on = long * (along - 0.7)
            val lift = if (out == 0.0) along else along * wide / hypot(along * wide, out * long)
            cut(tipX + sideY * on, tipY - sideX * on, sideX, sideY, wide * out, lift, shade, first = at == -EAR)
        }
    }

    /**
     * One cut across a reed at [x], [y]: [half] to each side of it, which is where [sideX], [sideY] points. [lift] is how
     * much its edge looks ahead: 0 on the side of a blade, 1 at the very end. It is joined to the cut before it.
     */
    private fun cut(x: Double, y: Double, sideX: Double, sideY: Double, half: Double, lift: Double, shade: Int, first: Boolean) {
        val out = sqrt(1 - lift * lift)
        val thin = lift == 0.0 && half < soft
        val into = if (thin) half else soft
        // What is thinner than a pixel is paler instead.
        val full = if (thin) shade.faded((shade ushr 24) / 255.0 * 2 * half / (half + soft)) else shade
        if ((count + 4) * 2 > points.size) grow()
        put(x, y, sideX, sideY, half + out * soft, lift * soft, shade and 0xFFFFFF)
        put(x, y, sideX, sideY, half - out * into, -lift * into, full)
        put(x, y, sideX, sideY, -(half - out * into), -lift * into, full)
        put(x, y, sideX, sideY, -(half + out * soft), lift * soft, shade and 0xFFFFFF)
        if (first) return
        for (strip in 0..2) {
            val from = count - 8 + strip
            corner(from)
            corner(from + 1)
            corner(from + 4)
            corner(from + 1)
            corner(from + 5)
            corner(from + 4)
        }
    }

    private fun put(x: Double, y: Double, sideX: Double, sideY: Double, aside: Double, ahead: Double, colour: Int) {
        points[count * 2] = (x + sideX * aside + sideY * ahead).toFloat()
        points[count * 2 + 1] = (y + sideY * aside - sideX * ahead).toFloat()
        colours[count++] = colour
    }

    private fun corner(of: Int) {
        corners[ends++] = of.toShort()
    }

    private fun grow() {
        points = points.copyOf(points.size * 2)
        colours = colours.copyOf(points.size / 2)
        corners = corners.copyOf(points.size / 2 * 5)
    }

    private companion object {
        /** Where a round end is cut, by how much its edge looks ahead there. */
        val ROUND = doubleArrayOf(0.5, sqrt(0.75), 1.0)
        const val EAR = 5
    }
}

/** Paints reeds one by one, each in its own shade, on a canvas that counts in points. */
class ReedPen(private val ink: Int) {
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val path = Path()

    fun draw(canvas: Canvas, reed: ReedShape) {
        // Not out of the ground yet.
        if (reed.grown <= 0) return
        path.rewind()
        path.blade(reed)
        brush.color = ink.faded(reed.ink)
        canvas.drawPath(path, brush)
    }
}

internal fun Int.faded(alpha: Double): Int = (this and 0xFFFFFF) or ((alpha.coerceIn(0.0, 1.0) * 255 + 0.5).toInt() shl 24)

/** One reed: widest at the foot, thin at the tip, and round at both ends. */
private fun Path.blade(shape: ReedShape) = with(shape) {
    val half = thick / 2
    val low = atan2(bellyY - footY, bellyX - footX) + PI / 2
    val high = atan2(tipY - bellyY, tipX - bellyX) + PI / 2
    val middle = (low + high) / 2
    val waist = half * ReedField.mix(taper, 1.0, 0.6)
    moveTo((footX + cos(low) * half).toFloat(), (footY + sin(low) * half).toFloat())
    quadTo(
        (bellyX + cos(middle) * waist).toFloat(), (bellyY + sin(middle) * waist).toFloat(),
        (tipX + cos(high) * half * taper).toFloat(), (tipY + sin(high) * half * taper).toFloat(),
    )
    halfCircle(tipX, tipY, half * taper, high)
    quadTo(
        (bellyX - cos(middle) * waist).toFloat(), (bellyY - sin(middle) * waist).toFloat(),
        (footX - cos(low) * half).toFloat(), (footY - sin(low) * half).toFloat(),
    )
    halfCircle(footX, footY, half, low + PI)
    close()
}

/** Half a circle, against the clock from [from]. */
private fun Path.halfCircle(x: Double, y: Double, radius: Double, from: Double) = arcTo(
    (x - radius).toFloat(), (y - radius).toFloat(), (x + radius).toFloat(), (y + radius).toFloat(),
    Math.toDegrees(from).toFloat(), -180f, false,
)

/** Without [hasSun] the page itself shows that the microphone is open, or none is. */
fun reedPainter(palette: BauspielPalette, density: Float, ink: Int = palette.ink.toArgb(), hasSun: Boolean = true) = ReedPainter(
    ink = ink, sun = if (hasSun) palette.live.toArgb() else null, sunHigh = Bauspiel.Brand.dot.toArgb(), density = density,
)

/**
 * A frame of the reeds draws the reeds again, and not the page around them. Lines of
 * writing begin where the reader's do, and so does the wind.
 */
private fun Modifier.ownLayer(rightToLeft: Boolean) = graphicsLayer { scaleX = if (rightToLeft) -1f else 1f }

/**
 * The recording, drawn. [level] is the loudness from the microphone, 0 to 1. It is
 * asked for at every frame, so that a sound does not compose the page again.
 * It says nothing to a screen reader: the words beside it do.
 */
@Composable
fun Reeds(
    phase: ReedField.Phase,
    level: () -> Float,
    modifier: Modifier = Modifier,
    size: ReedField.Size = ReedField.Size.STAGE,
) {
    val palette = BauspielPaletteCurrent
    val motion = remember { ReedMotion(size) }
    val loud by rememberUpdatedState(level)
    var drawn by remember { mutableLongStateOf(0L) }
    val density = LocalDensity.current.density
    LaunchedEffect(phase) {
        motion.turnTo(phase)
        do {
            val more = withFrameNanos { now ->
                drawn = now
                motion.move(now, loud(), still = !ValueAnimator.areAnimatorsEnabled())
            }
            delay(motion.rest)
        } while (more)
    }
    val rightToLeft = LocalLayoutDirection.current == LayoutDirection.Rtl
    Spacer(
        modifier
            .clearAndSetSemantics {}
            .ownLayer(rightToLeft)
            .onSizeChanged { motion.grow((it.width / density).toDouble(), (it.height / density).toDouble()) }
            .drawWithCache {
                // The small field has no room for a sun, so the reeds are red themselves.
                val painter = reedPainter(palette, density, ink = (if (size == ReedField.Size.CAPSULE) palette.live else palette.ink).toArgb())
                onDrawBehind {
                    // Read here, so that every frame is drawn without composing the page again.
                    drawn
                    drawIntoCanvas { canvas -> motion.field?.let { painter.draw(canvas.nativeCanvas, it) } }
                }
            },
    )
}

/**
 * The field of the welcome page. No microphone is open, so it has no sun and
 * only a light breeze, and a finger that moves over the reeds strokes them.
 */
@Composable
fun QuietReeds(modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    val density = LocalDensity.current.density
    val rightToLeft = LocalLayoutDirection.current == LayoutDirection.Rtl
    val motion = remember { ReedMotion(ReedField.Size.STAGE).apply { turnTo(ReedField.Phase.LISTENING) } }
    val moves = remember { ValueAnimator.areAnimatorsEnabled() }
    var drawn by remember { mutableLongStateOf(0L) }
    LaunchedEffect(Unit) {
        while (moves || drawn == 0L) {
            withFrameNanos { now ->
                motion.move(now, ReedField.breeze(motion.field?.time ?: 0.0).toFloat(), still = !moves)
                if (motion.field != null) drawn = now
            }
            // Between two gusts the reeds only breathe.
            delay(motion.rest)
        }
    }
    Spacer(
        modifier
            .clearAndSetSemantics {}
            .ownLayer(rightToLeft)
            .onSizeChanged { motion.grow((it.width / density).toDouble(), (it.height / density).toDouble()) }
            .pointerInput(Unit) {
                awaitEachGesture {
                    awaitFirstDown()
                    do {
                        val change = awaitPointerEvent().changes.first()
                        val passed = change.uptimeMillis - change.previousUptimeMillis
                        if (moves && passed > 0) {
                            val speed = (change.position.x - change.previousPosition.x) / density * 1000.0 / passed
                            motion.field?.brush((change.position.x / density).toDouble(), speed)
                        }
                    } while (change.pressed)
                }
            }
            .drawWithCache {
                val painter = reedPainter(palette, density, hasSun = false)
                onDrawBehind {
                    drawn
                    drawIntoCanvas { canvas -> motion.field?.let { painter.draw(canvas.nativeCanvas, it) } }
                }
            },
    )
}

/**
 * The statistics: one reed for every day in [words]. A finger that moves along
 * reads the days out to [onDay], null when it lifts, and the reeds give way to it.
 */
@Composable
fun DayField(words: List<Long>, day: Int?, onDay: (Int?) -> Unit, modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    val haptics = LocalHapticFeedback.current
    val density = LocalDensity.current.density
    val rightToLeft = LocalLayoutDirection.current == LayoutDirection.Rtl
    val read by rememberUpdatedState(onDay)
    val moves = remember { ValueAnimator.areAnimatorsEnabled() }
    var field by remember(words) { mutableStateOf<ReedField?>(null) }
    var moving by remember(words) { mutableStateOf(true) }
    var drawn by remember { mutableLongStateOf(0L) }

    LaunchedEffect(field, moving) {
        val reeds = field ?: return@LaunchedEffect
        var last = 0L
        while (moving) {
            withFrameNanos { now ->
                reeds.step(if (last == 0L) 0.0 else (now - last) / 1e9, 0.0, ReedField.Phase.LISTENING)
                last = now
                drawn = now
            }
            if (reeds.still) moving = false
        }
    }
    Spacer(
        modifier
            .ownLayer(rightToLeft)
            .onSizeChanged {
                val old = field
                field = ReedField.plantDays(words, (it.width / density).toDouble(), (it.height / density).toDouble()).also { next ->
                    old?.let(next::goesOnFrom)
                    if (!moves) next.standAtOnce()
                }
            }
            .pointerInput(words) {
                var known: Int? = null
                fun touch(change: PointerInputChange) {
                    val x = change.position.x.coerceIn(0f, size.width - 1f)
                    val passed = change.uptimeMillis - change.previousUptimeMillis
                    if (moves && passed > 0) {
                        val speed = (x - change.previousPosition.x) / density * 1000.0 / passed
                        field?.brush((x / density).toDouble(), speed)
                        moving = true
                    }
                    val now = (x / size.width * words.size).toInt()
                    if (now != known) {
                        if (known != null) haptics.performHapticFeedback(HapticFeedbackType.SegmentFrequentTick)
                        known = now
                        read(now)
                    }
                }
                awaitEachGesture {
                    val down = awaitFirstDown()
                    touch(down)
                    val drag = awaitHorizontalTouchSlopOrCancellation(down.id) { change, _ ->
                        change.consume()
                        touch(change)
                    }
                    if (drag != null) {
                        horizontalDrag(drag.id) {
                            touch(it)
                            it.consume()
                        }
                    }
                    known = null
                    read(null)
                }
            }
            .drawWithCache {
                val painter = reedPainter(palette, density)
                onDrawBehind {
                    drawn
                    val reeds = field ?: return@onDrawBehind
                    reeds.chosen = day ?: words.lastIndex
                    drawIntoCanvas { canvas -> painter.draw(canvas.nativeCanvas, reeds) }
                }
            },
    )
}
