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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.model.ShownWord
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent

/**
 * The words of a take as a reader meets them, paragraphs and all. While the take plays, the words still to
 * come are paler and the one being said is marked. Both are drawn over the finished text, so a long one is
 * not laid out again with every word.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ReadText(
    text: String,
    words: List<ShownWord>,
    style: TextStyle,
    /** How many words have been said, or null when the take is not being played. */
    spoken: Int?,
    /** The word with a mark behind it. */
    marked: Int?,
    /** A word to bring into sight, with this much room under it. */
    shown: Int?,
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

    LaunchedEffect(shown, roomPx) {
        val word = shown?.let(words::getOrNull) ?: return@LaunchedEffect
        val box = layout?.takeIf { it.layoutInput.text.length >= word.end }?.getBoundingBox(word.start) ?: return@LaunchedEffect
        sight.bringIntoView(box.copy(top = box.top - box.height, bottom = box.bottom + roomPx))
    }

    Text(
        text = text,
        style = style,
        color = palette.ink,
        onTextLayout = { layout = it },
        modifier = modifier
            .fillMaxWidth()
            .bringIntoViewRequester(sight)
            .pointerInput(onTap != null) {
                if (tap == null) return@pointerInput
                detectTapGestures { place ->
                    val offset = layout?.getOffsetForPosition(place) ?: return@detectTapGestures
                    ShownWord.at(tappable, offset)?.let { tap?.invoke(it) }
                }
            }
            .drawWithContent {
                val lines = layout?.takeIf { it.layoutInput.text.text == text }
                marked?.let(words::getOrNull)?.let { word -> lines?.let { drawMark(it, word, palette.soft2) } }
                drawContent()
                val next = spoken?.let(words::getOrNull) ?: return@drawWithContent
                lines?.let { drawPath(it.getPathForRange(next.start, text.length), palette.page, alpha = 0.45f) }
            },
    )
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
