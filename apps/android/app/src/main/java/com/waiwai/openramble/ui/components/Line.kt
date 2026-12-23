package com.waiwai.openramble.ui.components

import android.animation.ValueAnimator
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DoubleState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.graphics.withSave
import com.waiwai.openramble.model.Line
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.Winds
import com.waiwai.openramble.model.plantLine
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import java.io.File
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.min

/** Milliseconds in which the line of a new dictation grows. */
private const val GROWS = 700

/**
 * The room a line takes above the writing it stands on. Its tallest reeds reach a little higher, so that a
 * row with a line is hardly taller than one without.
 */
val LINE_ROOM = 18.dp

/** Points the last reed can lean beyond its foot. They are kept free for it. */
private const val LEANS = 12.0

/**
 * The line of a dictation, beside its time. It is a signature: it says nothing to a screen reader and a
 * finger goes through it. Its lower edge belongs on the line the time is written on.
 *
 * It grows if the dictation [isNew], and appears at its place if not. Where fewer reeds than a line needs
 * have room, there is none.
 */
@Composable
fun TakeLine(take: Take, sound: () -> File?, isNew: Boolean, modifier: Modifier = Modifier) {
    val ink = BauspielPaletteCurrent.ink.toArgb()
    val wasJustMade by rememberUpdatedState(isNew)
    var wind by remember(take.id) { mutableStateOf(Winds.known(take.id).orEmpty()) }
    var grows by remember(take.id) { mutableStateOf(false) }
    val shown = remember(take.id) { Animatable(if (wind.isEmpty()) 0f else 1f) }
    LaunchedEffect(take.id, take.audioFileName) {
        val measured = Winds.of(take.id, sound = sound)
        if (measured == wind) return@LaunchedEffect
        val moves = ValueAnimator.areAnimatorsEnabled()
        shown.snapTo(if (moves) 0f else 1f)
        grows = wasJustMade && moves
        wind = measured
        shown.animateTo(1f, tween(if (grows) GROWS else Bauspiel.Motion.Ms.move, easing = LinearEasing))
    }
    // The line keeps the room it had first, or it would jump when the word beside it goes.
    val room = remember(take.id) { floatArrayOf(Float.MAX_VALUE) }
    Spacer(
        modifier.height(LINE_ROOM).drawWithCache {
            room[0] = min(room[0], size.width / density)
            val free = room[0] - LEANS
            if (wind.isEmpty() || free < Line.SHORT * Line.GAP) return@drawWithCache onDrawBehind {}
            val line = plantLine(wind, free)
            val pen = ReedPen(ink)
            // One small picture, so that a row that is scrolled costs no more than an icon.
            val picture by lazy(LazyThreadSafetyMode.NONE) { pictureOf(line, density) }
            val brush = Paint()
            onDrawBehind {
                val top = size.height - Line.HEIGHT.dp.toPx()
                inReadingOrder { canvas ->
                    canvas.translate(0f, top)
                    if (grows && shown.value < 1f) {
                        canvas.scale(density, density)
                        pen.draw(canvas, line, grown = shown.value.toDouble())
                    } else {
                        brush.color = ink.faded(shown.value.toDouble())
                        canvas.drawBitmap(picture, 0f, 0f, brush)
                    }
                }
            }
        },
    )
}

/** Only how dark each place is: the colour comes when it is drawn. */
private fun pictureOf(line: Line, density: Float): Bitmap {
    val picture = Bitmap.createBitmap(
        ceil((line.width + LEANS) * density).toInt(), ceil(line.height * density).toInt(), Bitmap.Config.ALPHA_8,
    )
    val canvas = Canvas(picture)
    canvas.scale(density, density)
    ReedPen(Color.BLACK).draw(canvas, line)
    return picture
}

/**
 * The line of a dictation where it is heard, as wide as its place. [heard] is how much of it was heard, 0 to 1,
 * or null at rest. It is asked for every picture, so that the line moves without composing the page again.
 */
@Composable
fun PlayedLine(wind: List<Double>, heard: () -> Double?, modifier: Modifier = Modifier) {
    val ink = BauspielPaletteCurrent.ink.toArgb()
    val isStill = remember { !ValueAnimator.areAnimatorsEnabled() }
    Spacer(
        modifier.drawWithCache {
            val line = plantLine(wind, height = (size.height / density).toDouble(), gap = (size.width / density / wind.size).toDouble())
            val pen = ReedPen(ink)
            onDrawBehind {
                inReadingOrder { canvas ->
                    canvas.scale(density, density)
                    pen.draw(canvas, line, played = heard(), isStill = isStill)
                }
            }
        },
    )
}

/** How many reeds stand in a line that fills [width]: no closer and no further apart than a line can be read. */
fun reedsAcross(width: Dp): IntRange = ceil(width / 4.5.dp).toInt()..floor(width / 2.4.dp).toInt()

/**
 * Where the sound is, in seconds. The player says it 25 times a second, and in between it goes on with every
 * picture of the screen. While nothing plays there are no pictures to draw.
 */
@Composable
fun heardSoFar(position: () -> Double, isPlaying: Boolean): DoubleState {
    val said by rememberUpdatedState(position)
    val heard = remember { mutableDoubleStateOf(Snapshot.withoutReadObservation(position)) }
    LaunchedEffect(isPlaying) {
        if (!isPlaying) return@LaunchedEffect snapshotFlow { said() }.collect { heard.doubleValue = it }
        var last = withFrameNanos { it }
        while (true) {
            withFrameNanos { now ->
                val passed = (now - last) / 1e9
                last = now
                val next = heard.doubleValue + passed
                val off = said() - next
                // A jump is a jump, and a small difference is made up for on the way.
                heard.doubleValue = next + if (abs(off) > 0.25) off else off * min(1.0, passed * 6)
            }
        }
    }
    return heard
}

/** Draws from the left, and for a language that is written from the right the same in a mirror. */
internal inline fun DrawScope.inReadingOrder(crossinline draw: (Canvas) -> Unit) =
    scale(scaleX = if (layoutDirection == LayoutDirection.Rtl) -1f else 1f, scaleY = 1f) {
        drawIntoCanvas { canvas -> canvas.nativeCanvas.withSave { draw(this) } }
    }

/** The line, its left end at the origin. [Line.stand] says what [played], [grown] and [isStill] mean. */
internal fun ReedPen.draw(canvas: Canvas, line: Line, played: Double? = null, grown: Double = 1.0, isStill: Boolean = false) {
    for (at in line.reeds.indices) draw(canvas, line.stand(at, played, grown, isStill))
}
