package com.waiwai.openramble.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.model.ShapedLine
import com.waiwai.openramble.model.TextFlow
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent

private const val LINES_AT_ONCE = 24

/** A shaped dictation, with its Markdown marks drawn as a box, a dot or a title. */
@Composable
fun ShapedText(text: String, style: TextStyle, modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    val lines = remember(text) { ShapedLine.of(text) }
    // A long one comes a screen at a time, one with every picture, so that the page can be moved meanwhile.
    var shown by remember(lines) { mutableIntStateOf(LINES_AT_ONCE) }
    LaunchedEffect(lines) {
        while (shown < lines.size) withFrameNanos { shown += LINES_AT_ONCE }
    }
    val direction = if (TextFlow.isRightToLeft(text)) LayoutDirection.Rtl else LayoutDirection.Ltr
    val lineHeight = with(LocalDensity.current) { style.lineHeight.toDp() }

    CompositionLocalProvider(LocalLayoutDirection provides direction) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = modifier.fillMaxWidth()) {
            for (line in lines.subList(0, minOf(shown, lines.size))) {
                val words = @Composable {
                    Text(
                        text = line.words,
                        style = if (line.kind == ShapedLine.Kind.TITLE) style.copy(fontWeight = FontWeight.SemiBold) else style,
                        color = palette.ink,
                    )
                }
                if (line.kind == ShapedLine.Kind.TEXT || line.kind == ShapedLine.Kind.TITLE) {
                    words()
                    continue
                }
                Row {
                    // As tall as one line of the words, so the mark sits beside the first one.
                    Box(contentAlignment = Alignment.CenterStart, modifier = Modifier.width(28.dp).height(lineHeight)) {
                        if (line.kind == ShapedLine.Kind.TASK) {
                            Box(Modifier.size(18.dp).border(1.5.dp, palette.secondary, RoundedCornerShape(5.dp)))
                        } else {
                            Box(contentAlignment = Alignment.Center, modifier = Modifier.width(18.dp)) {
                                Box(Modifier.size(6.dp).background(palette.secondary, CircleShape))
                            }
                        }
                    }
                    words()
                }
            }
            if (shown < lines.size) ToCome()
        }
    }
}
