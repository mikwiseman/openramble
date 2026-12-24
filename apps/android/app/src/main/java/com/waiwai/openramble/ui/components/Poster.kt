package com.waiwai.openramble.ui.components

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.content.res.ResourcesCompat
import androidx.core.graphics.withSave
import com.waiwai.openramble.R
import com.waiwai.openramble.model.Year
import com.waiwai.openramble.model.risen
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPalette
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import kotlin.math.min

/** Milliseconds in which the page is written, from its first day to its last. */
private const val WRITES = 1600

/** The page of a year with what stands under it: how much was said, and in which months. */
class YearPage(val year: Year, val words: String, val span: String, val isMirrored: Boolean)

/** Paints [page], on the screen and into the file that is shared. A port of `drawYear` in `apps/desktop/ui/poster.js`. */
class YearPainter(context: Context, palette: BauspielPalette, private val page: YearPage) {
    private val year = page.year
    private val ink = palette.ink.toArgb()
    private val red = Bauspiel.Brand.dot.toArgb()
    private val pen = ReedPen(ink)
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)

    // The caption stands where writing begins, and at the other end of the line where the page is from.
    private val start = (if (page.isMirrored) year.right else year.left).toFloat()
    private val end = (if (page.isMirrored) year.left else year.right).toFloat()
    private val ahead = if (page.isMirrored) -1 else 1
    private val words = writing(context, R.font.onest_medium, 1.0, isAtStart = true)
    private val span = writing(context, R.font.onest_regular, 0.55, isAtStart = true)
    private val address = writing(context, R.font.onest_regular, 0.55, isAtStart = false)
    private val gap = (year.width * 0.02).toFloat()
    private val markSize = (year.width * 0.036).toFloat()
    private val mark = checkNotNull(context.getDrawable(R.drawable.bs_brand)).mutate().apply {
        setTint(ink)
        setBounds(0, 0, 16, 16)
    }

    init {
        // In some languages the caption is long. Then it is written smaller, and the address keeps its room.
        val room = (year.right - year.left).toFloat() - markSize * 1.35f - address.measureText(ADDRESS) - gap * 2
        val smaller = min(1f, room / (words.measureText(page.words) + gap + span.measureText(page.span)))
        words.textSize *= smaller
        span.textSize *= smaller
    }

    private fun writing(context: Context, font: Int, alpha: Double, isAtStart: Boolean) =
        Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).apply {
            typeface = ResourcesCompat.getFont(context, font)
            textSize = (year.width * 0.026).toFloat()
            color = ink.faded(alpha)
            textAlign = if (isAtStart == page.isMirrored) Paint.Align.RIGHT else Paint.Align.LEFT
        }

    /** Draws on [canvas] in the points of the year. [grown] goes from 0, an empty page, to 1. */
    fun draw(canvas: Canvas, grown: Double = 1.0) {
        canvas.withSave {
            if (page.isMirrored) scale(-1f, 1f, (year.width / 2).toFloat(), 0f)
            year.sun?.let { sun ->
                val up = risen(grown, sun.turn)
                brush.color = red.faded(up)
                drawCircle(sun.x.toFloat(), (sun.y + (1 - up) * year.height * 0.02).toFloat(), sun.radius.toFloat(), brush)
            }
            for (reed in year.reeds) pen.draw(this, reed.stand(grown))
        }
        val base = year.base.toFloat()
        canvas.drawText(page.words, start, base, words)
        canvas.drawText(page.span, start + ahead * (words.measureText(page.words) + gap), base, span)
        canvas.drawText(ADDRESS, end - ahead * markSize * 1.35f, base, address)
        canvas.withSave {
            translate(if (page.isMirrored) end else end - markSize, base - markSize * 14 / 16)
            scale(markSize / 16, markSize / 16)
            mark.draw(this)
        }
    }

    /** The picture that is shared: on [paper], and twice as large as the points of the year. */
    fun picture(paper: Int): Bitmap {
        val picture = Bitmap.createBitmap((year.width * 2).toInt(), (year.height * 2).toInt(), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(picture)
        canvas.drawColor(paper)
        canvas.scale(2f, 2f)
        draw(canvas)
        return picture
    }

    private companion object {
        const val ADDRESS = "ramble.is"
    }
}

/** The page of a year as a picture. It is written once, when it comes into sight, and a tap shares it. */
@Composable
fun YearPicture(painter: YearPainter, onShare: () -> Unit, modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    val name = stringResource(R.string.stats_picture)
    val pane = RoundedCornerShape(Bauspiel.Radius.pane)
    var isSeen by rememberSaveable { mutableStateOf(!ValueAnimator.areAnimatorsEnabled()) }
    val grown = remember { Animatable(if (isSeen) 1f else 0f) }
    LaunchedEffect(isSeen) {
        if (isSeen) grown.animateTo(1f, tween(WRITES, easing = LinearEasing))
    }
    Spacer(
        modifier
            .aspectRatio((Year.WIDTH / Year.HEIGHT).toFloat())
            // In the upper tenth is only the margin: from there on the first reeds are in sight.
            .onGloballyPositioned { if (it.boundsInWindow().height > it.size.height / 10) isSeen = true }
            // Kept as one picture, so that the page scrolls without drawing hundreds of reeds again.
            .graphicsLayer {
                compositingStrategy = CompositingStrategy.Offscreen
                shape = pane
                clip = true
            }
            .background(palette.sheet)
            .border(1.dp, palette.hairline, pane)
            .clickable(role = Role.Image, onClickLabel = stringResource(R.string.action_share), onClick = onShare)
            .semantics { contentDescription = name }
            .drawBehind {
                drawIntoCanvas { canvas ->
                    canvas.nativeCanvas.withSave {
                        val points = size.width / Year.WIDTH.toFloat()
                        scale(points, points)
                        painter.draw(this, grown.value.toDouble())
                    }
                }
            },
    )
}
