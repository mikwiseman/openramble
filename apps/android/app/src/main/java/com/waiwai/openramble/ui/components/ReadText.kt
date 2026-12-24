package com.waiwai.openramble.ui.components

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.getTextLayoutResult
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.model.ShownWord
import com.waiwai.openramble.model.WordTimeline
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Letters. What a longer text needs would be felt on the thread that draws, so another one does it. */
const val LONG_TEXT = 4_000

/** What [work] gives: at once where it is [quick], or else null until another thread has done it. */
@Composable
fun <T> rememberWork(quick: Boolean, vararg keys: Any?, work: () -> T): T? {
    if (quick) return remember(*keys) { work() }
    var done by remember(*keys) { mutableStateOf<T?>(null) }
    LaunchedEffect(*keys) { done = withContext(Dispatchers.Default) { work() } }
    return done
}

/**
 * The words of a take as a reader meets them, paragraphs and all. While the take plays, the words still to
 * come are paler and the one being said is marked. Both are drawn over the finished text, so a long one is
 * neither laid out nor drawn again with every word.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ReadText(
    text: String,
    words: List<ShownWord>,
    style: TextStyle,
    /** What has been said, or null when the take is not being played. Read only where it is drawn. */
    heard: () -> WordTimeline.Heard?,
    /** A word to mark and to bring into sight, with [room] under it. */
    selected: Int?,
    room: Dp,
    onTap: ((Int) -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val tap by rememberUpdatedState(onTap)
    val tappable by rememberUpdatedState(words)
    val sight = remember { BringIntoViewRequester() }
    val roomPx = with(LocalDensity.current) { room.toPx() }
    /** Which part of the text is on the screen, counted in [PART]s. */
    var part by remember { mutableIntStateOf(0) }

    LaunchedEffect(selected, roomPx) {
        val word = selected?.let(words::getOrNull) ?: return@LaunchedEffect
        val box = layout?.takeIf { it.layoutInput.text.length >= word.end }?.getBoundingBox(word.start) ?: return@LaunchedEffect
        sight.bringIntoView(box.copy(top = box.top - box.height, bottom = box.bottom + roomPx))
    }

    val drawn = modifier
        .fillMaxWidth()
        .bringIntoViewRequester(sight)
        .onGloballyPositioned { part = ((it.boundsInWindow().top - it.positionInWindow().y) / PART).toInt() }
        .pointerInput(onTap != null) {
            if (tap == null) return@pointerInput
            detectTapGestures { place ->
                val offset = layout?.getOffsetForPosition(place) ?: return@detectTapGestures
                ShownWord.at(tappable, offset)?.let { tap?.invoke(it) }
            }
        }
        .drawWithContent {
            val said = heard()
            val lines = layout?.takeIf { it.layoutInput.text.text == text }
            (selected ?: said?.marked)?.let(words::getOrNull)?.let { word -> lines?.let { drawMark(it, word, palette.wellHi) } }
            drawContent()
            val next = said?.spoken?.let(words::getOrNull) ?: return@drawWithContent
            lines?.let { drawToCome(it, next.start, part, palette.sheet) }
        }
        // The words stay as they are drawn while the mark moves.
        .graphicsLayer {}
    AnyText(text, style, palette.ink, drawn, onTextLayout = { layout = it })
}

/** The person's own words, which can be an hour of speech. A long text is laid out by another thread. */
@Composable
fun AnyText(
    text: String,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    onTextLayout: (TextLayoutResult) -> Unit = {},
) = if (text.length <= LONG_TEXT) {
    Text(text = text, style = style, color = color, onTextLayout = onTextLayout, modifier = modifier)
} else {
    LongText(text, style.copy(color = color), onTextLayout, modifier.fillMaxWidth())
}

@Composable
private fun LongText(text: String, style: TextStyle, onTextLayout: (TextLayoutResult) -> Unit, modifier: Modifier) {
    val laidOut by rememberUpdatedState(onTextLayout)
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val measurer = rememberTextMeasurer(cacheSize = 0)
    var width by remember { mutableIntStateOf(0) }
    LaunchedEffect(text, style, measurer, width) {
        if (width > 0) {
            layout = withContext(Dispatchers.Default) { measurer.measure(text, style, constraints = Constraints.fixedWidth(width)) }.also(laidOut)
        }
    }
    Layout(
        modifier = modifier
            .onSizeChanged { width = it.width }
            .semantics {
                this.text = AnnotatedString(text)
                getTextLayoutResult { found -> layout?.let(found::add) == true }
            }
            .drawBehind { layout?.let { drawText(it) } },
    ) { _, constraints ->
        layout(constraints.maxWidth, layout?.size?.height ?: ENDLESS) {}
    }
}

/** Stands in the place of words that are not there yet, higher than any text, so that a page keeps its place in it. */
@Composable
fun ToCome() = Layout { _, constraints -> layout(constraints.minWidth, ENDLESS) {} }

/** Pales the words from [start] on, as far as they are near the screen. */
private fun DrawScope.drawToCome(layout: TextLayoutResult, start: Int, part: Int, color: Color) {
    val first = layout.getLineForVerticalPosition((part - 1f) * PART)
    val last = layout.getLineForVerticalPosition((part + 3f) * PART)
    val from = maxOf(start, layout.getLineStart(first))
    val to = layout.getLineEnd(last)
    if (from < to) drawPath(layout.getPathForRange(from, to), color, alpha = 0.45f)
}

private fun DrawScope.drawMark(layout: TextLayoutResult, word: ShownWord, color: Color) {
    val bounds = layout.getPathForRange(word.start, word.end).getBounds()
    val side = 3.dp.toPx()
    drawRoundRect(
        color = color,
        topLeft = bounds.topLeft.copy(x = bounds.left - side),
        size = bounds.size.copy(width = bounds.width + side * 2),
        cornerRadius = CornerRadius(6.dp.toPx()),
    )
}

/** Pixels. Three of them reach from any place on the screen to well below it. */
private const val PART = 2_048f

/** Pixels. A text whose height is not known yet is higher than any other, so that a page keeps its place in it. */
private const val ENDLESS = 1 shl 20
