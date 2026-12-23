package com.waiwai.openramble.ui.components

import android.animation.ValueAnimator
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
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
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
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
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/** Moves a field with the frames of the screen, and only while there is something to see. */
class ReedMotion(private val size: ReedField.Size, private val seed: Int = 7) {
    var field: ReedField? = null
        private set
    private var phase = ReedField.Phase.RESTING
    private var last = 0L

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
        if (still) {
            // Without animations the reeds stand, and only the sun says how loud it is.
            repeat(12) { field.step(0.1, 0.0, phase) }
            field.reeds.forEach { it.lean = 0.0 }
            field.level = if (phase == ReedField.Phase.LISTENING) level.toDouble() else 0.0
        } else {
            field.step(if (last == 0L) 0.0 else (nanos - last) / 1e9, level.toDouble(), phase)
        }
        last = nanos
        return field.isMoving(phase)
    }

    /**
     * How long the next picture can wait: while no voice is heard the reeds only
     * breathe, too slowly to need every frame of the screen.
     */
    val rest: Long get() = if (this.field?.isBreathing(phase) == true) 50 else 0

    /** Nothing stands on the ground, and nothing is about to grow. */
    val isBare: Boolean get() = phase == ReedField.Phase.RESTING && (this.field?.grown ?: 0.0) == 0.0
}

/** Paints a field. One brush for the page and for the voice keyboard. */
class ReedPainter(private val ink: Int, private val sun: Int?, private val sunHigh: Int, private val density: Float) {
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val eraser = Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_OUT) }

    /** Reeds of one shade are filled together: a few dozen shapes, not hundreds. */
    private val shades = arrayOfNulls<Path>(SHADES + 1)
    private val oval = Path()
    private val turned = Matrix()
    private val shape = ReedShape()

    /** The mist of a field that stands is the same in every picture. */
    private var mist: Shader? = null
    private var mistHeight = 0.0
    private var mistDeep = 0.0

    fun draw(canvas: Canvas, field: ReedField) {
        val stage = field.size == ReedField.Size.STAGE
        val restore = canvas.save()
        canvas.scale(density, density)
        // The glow of a loud voice reaches over the field.
        if (stage) canvas.saveLayer(0f, -(field.height * SKY).toFloat(), field.width.toFloat(), field.height.toFloat(), null)
        if (stage && sun != null) sun(canvas, field, sun)
        var depth = 0
        for (reed in field.reeds) {
            // The far row is painted before the near one.
            if (reed.depth != depth) {
                fill(canvas)
                depth = reed.depth
            }
            if (!field.shape(reed, shape)) continue
            val shade = (shape.ink * SHADES).roundToInt()
            if (shade == 0) continue
            val path = shades[shade] ?: Path().also { shades[shade] = it }
            blade(path, shape)
            if (reed.ear && shape.lying == 0.0) ear(path, shape, reed)
        }
        fill(canvas)
        if (stage && field.lying < 1) mist(canvas, field)
        canvas.restoreToCount(restore)
    }

    private fun fill(canvas: Canvas) {
        brush.shader = null
        shades.forEachIndexed { shade, path ->
            if (path == null || path.isEmpty) return@forEachIndexed
            brush.color = ink.faded(shade.toDouble() / SHADES)
            canvas.drawPath(path, brush)
            path.rewind()
        }
    }

    /** One reed: widest at the foot, thin at the tip, and round at both ends. */
    private fun blade(path: Path, shape: ReedShape) = with(shape) {
        val half = thick / 2
        val low = atan2(bellyY - footY, bellyX - footX) + PI / 2
        val high = atan2(tipY - bellyY, tipX - bellyX) + PI / 2
        val middle = (low + high) / 2
        val waist = half * ReedField.mix(taper, 1.0, 0.6)
        path.moveTo(footX, low, half, footY)
        path.quadTo(
            (bellyX + cos(middle) * waist).toFloat(), (bellyY + sin(middle) * waist).toFloat(),
            (tipX + cos(high) * half * taper).toFloat(), (tipY + sin(high) * half * taper).toFloat(),
        )
        path.arc(tipX, tipY, half * taper, high)
        path.quadTo(
            (bellyX - cos(middle) * waist).toFloat(), (bellyY - sin(middle) * waist).toFloat(),
            (footX - cos(low) * half).toFloat(), (footY - sin(low) * half).toFloat(),
        )
        path.arc(footX, footY, half, low + PI)
        path.close()
    }

    private fun Path.moveTo(x: Double, angle: Double, by: Double, y: Double) =
        moveTo((x + cos(angle) * by).toFloat(), (y + sin(angle) * by).toFloat())

    /** Half a circle, against the clock from [from]. */
    private fun Path.arc(x: Double, y: Double, radius: Double, from: Double) = arcTo(
        (x - radius).toFloat(), (y - radius).toFloat(), (x + radius).toFloat(), (y + radius).toFloat(),
        Math.toDegrees(from).toFloat(), -180f, false,
    )

    /**
     * The seed head on some of the reeds: a slim drop that ends at the tip. It is
     * drawn the same way round as the blade, or the two would cut a hole.
     */
    private fun ear(path: Path, shape: ReedShape, reed: ReedField.Reed) {
        val angle = atan2(shape.tipY - shape.bellyY, shape.tipX - shape.bellyX)
        val long = (6 + reed.length * 0.045) * shape.grown
        val x = shape.tipX - cos(angle) * long * 0.7
        val y = shape.tipY - sin(angle) * long * 0.7
        val wide = reed.width * 0.85
        oval.rewind()
        oval.addOval((x - long).toFloat(), (y - wide).toFloat(), (x + long).toFloat(), (y + wide).toFloat(), Path.Direction.CCW)
        turned.setRotate(Math.toDegrees(angle).toFloat(), x.toFloat(), y.toFloat())
        path.addPath(oval, turned)
    }

    /** The feet of the reeds are lost in mist, so the field has no hard edge. */
    private fun mist(canvas: Canvas, field: ReedField) {
        val top = (field.height * 0.72).toFloat()
        val bottom = field.height.toFloat()
        val deep = 1 - ReedField.ease(field.lying)
        if (mist == null || mistHeight != field.height || mistDeep != deep) {
            mist = LinearGradient(0f, top, 0f, bottom, 0, BLACK.faded(deep), Shader.TileMode.CLAMP)
            mistHeight = field.height
            mistDeep = deep
        }
        eraser.shader = mist
        canvas.drawRect(0f, top, field.width.toFloat(), bottom, eraser)
    }

    /** The sun is the recording light: up while the microphone is open. */
    private fun sun(canvas: Canvas, field: ReedField, sun: Int) {
        val up = ReedField.ease(field.grown) * (1 - ReedField.ease(field.down))
        if (up <= 0) return
        val radius = (min(field.width * 0.8, field.height) * 0.145 * (1 + field.level * 0.06)).toFloat()
        val x = (field.width / 2).toFloat()
        val y = ReedField.mix(field.height * 0.86, field.height * 0.4, up).toFloat()
        val reach = radius * (2.3f + field.level.toFloat() * 1.5f)
        val glow = sunHigh.faded((0.16 + 0.14 * field.level) * up)
        brush.color = BLACK
        brush.shader = RadialGradient(
            x, y, reach, intArrayOf(glow, glow, sunHigh.faded(0.0)), floatArrayOf(0f, radius * 0.7f / reach, 1f), Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(x, y, reach, brush)
        brush.shader = LinearGradient(x, y - radius, x, y + radius, sunHigh.faded(up), sun.faded(up), Shader.TileMode.CLAMP)
        canvas.drawCircle(x, y, radius, brush)
    }

    private companion object {
        const val BLACK = 0xFF000000.toInt()

        /** Steps of ink between nothing and full: finer than an eye can tell. */
        const val SHADES = 48

        /** A loud voice lights this much of the field's height above it too. */
        const val SKY = 0.19

        fun Int.faded(alpha: Double): Int = (this and 0xFFFFFF) or ((alpha.coerceIn(0.0, 1.0) * 255 + 0.5).toInt() shl 24)
    }
}

/** Without [hasSun] the page itself shows that the microphone is open, or none is. */
fun reedPainter(palette: BauspielPalette, density: Float, ink: Int = palette.ink.toArgb(), hasSun: Boolean = true) = ReedPainter(
    ink = ink, sun = if (hasSun) palette.live.toArgb() else null, sunHigh = Bauspiel.Brand.dot.toArgb(), density = density,
)

/**
 * The recording, drawn. [level] is the loudness from the microphone, 0 to 1, asked for every picture.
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
            // Lines of writing begin where the reader's do, and so does the wind.
            .scale(scaleX = if (rightToLeft) -1f else 1f, scaleY = 1f)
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
        }
    }
    Spacer(
        modifier
            .clearAndSetSemantics {}
            .scale(scaleX = if (rightToLeft) -1f else 1f, scaleY = 1f)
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
            .scale(scaleX = if (rightToLeft) -1f else 1f, scaleY = 1f)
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
