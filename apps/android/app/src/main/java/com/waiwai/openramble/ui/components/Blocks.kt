package com.waiwai.openramble.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.progressSemantics
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.foundation.text.modifiers.TextAutoSizeLayoutScope
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.Hyphens
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import com.waiwai.openramble.R
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.balancedStyle
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlin.math.roundToInt

private val BlockShape = RoundedCornerShape(Bauspiel.Radius.block)

/** The widest a page of text gets: on a tablet it stands in the middle. */
val PAGE_WIDTH = 640.dp

/** Where everything on a page begins and ends. */
val PAGE_EDGE = 20.dp

/**
 * The margin that keeps a page of text no wider than [PAGE_WIDTH] and at least [edge] from
 * the side, also where a phone on its side has its buttons or its camera there.
 */
@Composable
fun pageEdge(edge: Dp = PAGE_EDGE): Dp {
    val direction = LocalLayoutDirection.current
    val bars = WindowInsets.systemBars.union(WindowInsets.displayCutout).asPaddingValues()
    val side = maxOf(bars.calculateLeftPadding(direction), bars.calculateRightPadding(direction))
    return maxOf(edge + side, (LocalConfiguration.current.screenWidthDp.dp - PAGE_WIDTH) / 2)
}

/**
 * Words with something beside them, such as a name and its button. Where a word would break,
 * or the words would get less than two fifths of the line, the other thing stands under them.
 */
@Composable
fun Beside(
    modifier: Modifier = Modifier,
    gap: Dp = 8.dp,
    words: @Composable () -> Unit,
    other: @Composable () -> Unit,
) = Layout(contents = listOf(words, other), modifier = modifier) { (left, right), constraints ->
    val loose = constraints.copy(minWidth = 0, minHeight = 0)
    val side = right.map { it.measure(loose) }
    val sideWidth = side.maxOfOrNull { it.width } ?: 0
    val space = if (sideWidth > 0) gap.roundToPx() else 0
    val room = constraints.maxWidth - sideWidth - space
    val longestWord = left.maxOfOrNull { it.minIntrinsicWidth(Constraints.Infinity) } ?: 0
    val wholeLine = left.maxOfOrNull { it.maxIntrinsicWidth(Constraints.Infinity) } ?: 0
    val stands = wholeLine <= room || (longestWord <= room && room >= constraints.maxWidth * 2 / 5)
    val said = left.map { it.measure(if (stands) loose.copy(maxWidth = room) else loose) }
    val saidWidth = said.maxOfOrNull { it.width } ?: 0
    val saidHeight = said.maxOfOrNull { it.height } ?: 0
    val sideHeight = side.maxOfOrNull { it.height } ?: 0
    if (stands) {
        val width = constraints.constrainWidth(saidWidth + space + sideWidth)
        val height = constraints.constrainHeight(maxOf(saidHeight, sideHeight))
        layout(width, height) {
            said.forEach { it.placeRelative(0, (height - it.height) / 2) }
            side.forEach { it.placeRelative(width - sideWidth, (height - it.height) / 2) }
        }
    } else {
        val height = constraints.constrainHeight(saidHeight + space + sideHeight)
        layout(constraints.constrainWidth(maxOf(saidWidth, sideWidth)), height) {
            said.forEach { it.placeRelative(0, 0) }
            side.forEach { it.placeRelative(0, saidHeight + space) }
        }
    }
}

/** A short label that has to stay on [lines] lines: where it does not fit, its letters get smaller. */
@Composable
fun FittingText(
    text: String,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    lines: Int = 1,
    textAlign: TextAlign = TextAlign.Center,
) = BasicText(
    text = text,
    style = style.copy(color = color, textAlign = textAlign),
    maxLines = lines,
    softWrap = lines > 1,
    // With an ellipsis the letters always shrink to the smallest size (Compose 1.8).
    overflow = TextOverflow.Clip,
    // An em grows with the letters, so the line height has to follow them.
    autoSize = TextAutoSize.StepBased(minFontSize = style.fontSize * 0.4f, maxFontSize = style.fontSize, stepSize = 0.5.sp),
    modifier = modifier,
)

/** Text with every word whole: where one is wider than the room for it, all the letters get smaller. */
@Composable
fun WholeWords(
    text: String,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    textAlign: TextAlign = TextAlign.Start,
) = BasicText(
    text = text,
    style = style.copy(
        color = color,
        textAlign = textAlign,
        hyphens = Hyphens.None,
        lineBreak = LineBreak.Heading,
        // Smaller letters stand on closer lines.
        lineHeight = if (style.lineHeight.isSp) (style.lineHeight.value / style.fontSize.value).em else style.lineHeight,
    ),
    autoSize = NoBrokenWord(style.fontSize),
    modifier = modifier,
)

private data class NoBrokenWord(private val largest: TextUnit) : TextAutoSize {
    override fun TextAutoSizeLayoutScope.getFontSize(constraints: Constraints, text: AnnotatedString): TextUnit =
        generateSequence(1f) { it - 0.05f }
            .takeWhile { it > 0.5f }
            .map { largest * it }
            .firstOrNull { size -> performLayout(constraints, text, size).let { !breaksAWord(it) && !leavesALine(it) } }
            ?: (largest * 0.5f)

    /** Lines that are balanced keep a word that is too wide for them whole, and let it run out. */
    private fun leavesALine(drawn: TextLayoutResult): Boolean =
        (0 until drawn.lineCount).any { drawn.getLineRight(it) - drawn.getLineLeft(it) > drawn.size.width + 1f }

    private fun breaksAWord(drawn: TextLayoutResult): Boolean {
        val text = drawn.layoutInput.text
        return (0 until drawn.lineCount - 1).any { line ->
            val end = drawn.getLineEnd(line)
            text[end - 1].isLetter() && text[end].isLetter()
        }
    }
}

@Composable
fun InkButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    wide: Boolean = false,
    enabled: Boolean = true,
) = PaperButton(text, onClick, modifier, wide, enabled, ButtonStyle.Ink)

@Composable
fun SoftButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    wide: Boolean = false,
    enabled: Boolean = true,
) = PaperButton(text, onClick, modifier, wide, enabled, ButtonStyle.Soft)

@Composable
fun QuietButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) = PaperButton(text, onClick, modifier, false, enabled, ButtonStyle.Quiet)

@Composable
fun DangerButton(text: String, onClick: () -> Unit) =
    PaperButton(text, onClick, Modifier, false, true, ButtonStyle.Danger)

private enum class ButtonStyle { Ink, Soft, Quiet, Danger }

// Animate the face inside its target. The finger and keyboard focus stay put.
@Composable
private fun Modifier.pressFace(pressed: Boolean): Modifier {
    if (!android.animation.ValueAnimator.areAnimatorsEnabled()) return this
    val amount = animateFloatAsState(
        targetValue = if (pressed) 0.97f else 1f,
        animationSpec = tween(
            durationMillis = if (pressed) Bauspiel.Motion.Ms.press else Bauspiel.Motion.Ms.release,
            easing = Bauspiel.Motion.Curves.out,
        ),
        label = "buttonPress",
    )
    // Read where it is drawn: a button that gives way composes nothing.
    return graphicsLayer {
        scaleX = amount.value
        scaleY = amount.value
    }
}

@Composable
private fun Modifier.focusRing(interaction: MutableInteractionSource): Modifier {
    val focused by interaction.collectIsFocusedAsState()
    return if (focused) border(Bauspiel.Line.focusRing, BauspielPaletteCurrent.ink, CircleShape) else this
}

@Composable
private fun PaperButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier,
    wide: Boolean,
    enabled: Boolean,
    style: ButtonStyle,
) {
    val palette = BauspielPaletteCurrent
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg = when {
        !enabled -> if (style == ButtonStyle.Quiet) Color.Transparent else palette.well
        style == ButtonStyle.Ink -> if (pressed) palette.ink3 else palette.ink
        style == ButtonStyle.Danger -> palette.dangerTint
        pressed -> palette.wellHi
        style == ButtonStyle.Soft -> palette.well
        else -> Color.Transparent
    }
    val fg = when {
        !enabled -> palette.secondary
        style == ButtonStyle.Ink -> palette.onInk
        style == ButtonStyle.Danger -> palette.danger
        else -> palette.ink
    }
    val padding = when {
        wide -> 24.dp
        style == ButtonStyle.Quiet -> Bauspiel.Size.quietPadding
        else -> Bauspiel.Size.buttonPadding
    }
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .focusRing(interaction)
            .clickable(
                enabled = enabled,
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .pressFace(pressed && enabled)
            .then(if (wide) Modifier.fillMaxWidth() else Modifier)
            .defaultMinSize(
                minWidth = if (style == ButtonStyle.Quiet) Bauspiel.Size.target else Bauspiel.Size.buttonMinWidth,
                minHeight = if (wide) Bauspiel.Size.controlWide else Bauspiel.Size.control,
            )
            .background(bg, CircleShape)
            .padding(horizontal = padding, vertical = 6.dp),
    ) {
        val label = labelCase(text)
        // One word stays whole; more of them may take a second line.
        if (label.any(Char::isWhitespace)) {
            Text(text = label, style = Bauspiel.Typography.label.balancedStyle(), color = fg, textAlign = TextAlign.Center)
        } else {
            FittingText(text = label, style = Bauspiel.Typography.label.textStyle(), color = fg)
        }
    }
}

@Composable
fun IconBlock(
    @DrawableRes iconRes: Int,
    contentDesc: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    tint: Color? = null,
) {
    val palette = BauspielPaletteCurrent
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(Bauspiel.Size.target)
            .focusRing(interaction)
            .clickable(
                enabled = enabled,
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .semantics { contentDescription = contentDesc },
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .pressFace(pressed && enabled)
                .size(Bauspiel.Size.iconBlock)
                .clip(CircleShape)
                .background(if (pressed && enabled) palette.wellHi else palette.well),
        ) {
            Icon(
                painter = painterResource(iconRes),
                contentDescription = null,
                tint = tint ?: if (enabled) palette.ink else palette.secondary,
                modifier = Modifier.size(Bauspiel.Size.icon),
            )
        }
    }
}

/**
 * The top of every page inside the app: the way back, then what the page is.
 * The round face of the button stands on the page's [edge], not its larger target.
 */
@Composable
fun PageBar(
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    edge: Dp = PAGE_EDGE,
    enabled: Boolean = true,
    trailing: (@Composable () -> Unit)? = null,
    title: @Composable () -> Unit,
) {
    val overhang = (Bauspiel.Size.target - Bauspiel.Size.iconBlock) / 2
    // An offset, because a page that has its margin already gives an edge of nothing.
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = edge, vertical = 8.dp),
    ) {
        IconBlock(R.drawable.bs_il_back, stringResource(R.string.action_back), onBack, Modifier.offset(x = -overhang), enabled)
        Spacer(Modifier.width(12.dp - overhang * 2))
        Box(Modifier.weight(1f)) { title() }
        trailing?.invoke()
    }
}

/** The name of a page beside its way back. */
@Composable
fun PageTitle(text: String) = WholeWords(
    text = text,
    style = Bauspiel.Typography.title.textStyle(),
    color = BauspielPaletteCurrent.ink,
    modifier = Modifier.semantics { heading() },
)

/** For an [IconBlock] at the end of a line: its round face, not its target, ends where the line does. */
fun Modifier.endsAtEdge(): Modifier = offset(x = (Bauspiel.Size.target - Bauspiel.Size.iconBlock) / 2)

/** For a [QuietButton] at the end of a line: its letters end where the line does. */
fun Modifier.lettersEndAtEdge(): Modifier = offset(x = Bauspiel.Size.quietPadding)

/** The small mark that puts a card away. The finger gets a full target, and the card keeps its shape. */
@Composable
fun DismissMark(contentDesc: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(Bauspiel.Size.icon)
            .wrapContentSize(unbounded = true)
            .size(Bauspiel.Size.target)
            .focusRing(interaction)
            .clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = contentDesc },
    ) {
        Icon(
            painter = painterResource(R.drawable.bs_il_close),
            contentDescription = null,
            tint = if (pressed) BauspielPaletteCurrent.ink else BauspielPaletteCurrent.secondary,
            modifier = Modifier.pressFace(pressed).size(Bauspiel.Size.icon),
        )
    }
}

@Composable
fun CircleActionButton(
    @DrawableRes iconRes: Int,
    contentDesc: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    diameter: Dp = 52.dp,
    floating: Boolean = false,
) {
    val palette = BauspielPaletteCurrent
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(diameter)
            .focusRing(interaction)
            .pressFace(pressed)
            .then(
                if (floating) {
                    Modifier.floatingGlass(CircleShape)
                } else {
                    Modifier
                        .clip(CircleShape)
                        .background(if (pressed) palette.wellHi else palette.well)
                },
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .semantics { contentDescription = contentDesc },
    ) {
        Icon(
            painter = painterResource(iconRes),
            contentDescription = null,
            tint = palette.ink,
            modifier = Modifier.size(Bauspiel.Size.icon),
        )
    }
}

/** Recording changes the centre glyph, never the size or location of the target. */
@Composable
fun RecordBlock(
    recording: Boolean,
    paused: Boolean = false,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    onHoldRelease: (() -> Unit)? = null,
) {
    val description = stringResource(
        when {
            recording -> R.string.record_stop
            paused -> R.string.action_continue
            else -> R.string.record_start
        },
    )
    val haptics = LocalHapticFeedback.current
    val action by rememberUpdatedState(onClick)
    val release by rememberUpdatedState(onHoldRelease)
    val active by rememberUpdatedState(recording)
    var down by remember { mutableStateOf(false) }
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val touch = if (onHoldRelease == null) Modifier.clickable(role = Role.Button, onClick = action) else
        // The gesture inside uses up every touch. The rest is for a keyboard, a D-pad and TalkBack: a press is a tap.
        Modifier.focusRing(interaction).clickable(
            interactionSource = interaction,
            indication = null,
            role = Role.Button,
            onClick = { action() },
        ).pointerInput(Unit) {
            awaitEachGesture {
                val start = awaitFirstDown()
                start.consume()
                val starts = !active
                down = true
                haptics.performHapticFeedback(HapticFeedbackType.ContextClick)
                action()
                try {
                    val up = waitForUpOrCancellation()
                    up?.consume()
                    if (starts && (up == null || up.uptimeMillis - start.uptimeMillis >= 400L)) release?.invoke()
                } finally {
                    down = false
                }
            }
        }
    Box(contentAlignment = Alignment.Center,
        modifier = modifier.size(88.dp).then(touch).semantics { contentDescription = description }) {
        RecordFace(recording, Modifier.pressFace(down || pressed), size = 76.dp)
    }
}

@Composable
internal fun RecordFace(
    recording: Boolean,
    modifier: Modifier = Modifier,
    size: Dp = 72.dp,
) {
    val palette = BauspielPaletteCurrent
    val still = rememberGlassAccessibility().reduceMotion
    val progress = animateFloatAsState(if (recording) 1f else 0f,
        animationSpec = tween(if (still) 0 else Bauspiel.Motion.Ms.move, easing = Bauspiel.Motion.Curves.out),
        label = "Record shape")
    Box(modifier = modifier.size(size).floatingGlass(CircleShape)
        .border(1.dp, palette.glassEdge, CircleShape)
        .drawBehind {
            // From a circle to a square in the middle, on whole pixels.
            val side = (size * (.77f - .37f * progress.value)).roundToPx()
            drawRoundRect(
                color = Bauspiel.Brand.dot,
                topLeft = Offset(((this.size.width - side) / 2).roundToInt().toFloat(), ((this.size.height - side) / 2).roundToInt().toFloat()),
                size = Size(side.toFloat(), side.toFloat()),
                cornerRadius = CornerRadius((size * (.39f - .30f * progress.value)).toPx()),
            )
        })
}

@Composable
fun FieldBlock(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    singleLine: Boolean = true,
    maxLines: Int = if (singleLine) 1 else 4,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
) {
    val palette = BauspielPaletteCurrent
    var focused by remember { mutableStateOf(false) }
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        singleLine = singleLine,
        maxLines = maxLines,
        textStyle = Bauspiel.Typography.body.contentStyle().copy(color = palette.ink),
        cursorBrush = SolidColor(palette.ink),
        keyboardOptions = keyboardOptions,
        keyboardActions = keyboardActions,
        modifier = modifier
            .fillMaxWidth()
            .onFocusChanged { focused = it.isFocused }
            .semantics { contentDescription = placeholder },
        decorationBox = { inner ->
            Box(
                contentAlignment = Alignment.CenterStart,
                modifier = Modifier
                    .defaultMinSize(minHeight = Bauspiel.Size.control)
                    .background(palette.well, BlockShape)
                    .border(
                        if (focused) Bauspiel.Line.focusRing else 1.dp,
                        if (focused) palette.ink else palette.edge,
                        BlockShape,
                    )
                    .padding(horizontal = 12.dp, vertical = 10.dp),
            ) {
                if (value.isEmpty()) {
                    Text(
                        text = placeholder,
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.secondary,
                    )
                }
                inner()
            }
        },
    )
}

// The labelled settings row owns the single switch action and its state.
@Composable
fun BauspielSwitch(checked: Boolean, modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    val trackColor = animateColorAsState(
        targetValue = if (checked) palette.ink else palette.wellHi,
        animationSpec = tween(Bauspiel.Motion.Ms.slide),
        label = "switchTrack",
    )
    val knobSize = Bauspiel.Size.switchHeight - Bauspiel.Size.switchInset * 2
    val travel = Bauspiel.Size.switchWidth - knobSize - Bauspiel.Size.switchInset * 2
    val knobX = animateDpAsState(
        targetValue = if (checked) travel else 0.dp,
        animationSpec = tween(Bauspiel.Motion.Ms.slide, easing = Bauspiel.Motion.Curves.out),
        label = "switchKnob",
    )

    Box(
        contentAlignment = Alignment.CenterStart,
        modifier = modifier
            .size(Bauspiel.Size.switchWidth, Bauspiel.Size.switchHeight)
            .drawBehind { drawRoundRect(trackColor.value, cornerRadius = CornerRadius(size.minDimension / 2)) }
            .border(1.dp, if (checked) palette.ink else palette.edge, CircleShape)
            .padding(Bauspiel.Size.switchInset),
    ) {
        Box(
            modifier = Modifier
                .offset { IntOffset(knobX.value.roundToPx(), 0) }
                .size(knobSize)
                .background(if (checked) palette.onInk else palette.secondary, CircleShape),
        )
    }
}

@Composable
fun BauspielSegment(
    options: List<String>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(BlockShape)
            .background(palette.well)
            .padding(Bauspiel.Size.trayInset),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        options.forEachIndexed { idx, label ->
            val selected = idx == selectedIndex
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .defaultMinSize(minHeight = Bauspiel.Size.target)
                    .clip(BlockShape)
                    .background(if (selected) palette.raised else Color.Transparent)
                    .then(
                        if (selected) {
                            Modifier.border(Bauspiel.Line.segmentEdge, palette.edge, BlockShape)
                        } else {
                            Modifier
                        },
                    )
                    .selectable(selected = selected, role = Role.Tab) { onSelect(idx) }
                    .padding(horizontal = Bauspiel.Size.segmentPadding),
            ) {
                FittingText(
                    text = labelCase(label),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = if (selected) palette.ink else palette.secondary,
                )
            }
        }
    }
}

@Composable
fun ProgressBlocks(
    fraction: Float,
    modifier: Modifier = Modifier,
    stalled: Boolean = false,
) {
    val palette = BauspielPaletteCurrent
    val clamped = fraction.coerceIn(0f, 1f)
    Box(
        modifier = modifier
            .width(196.dp)
            .height(4.dp)
            .progressSemantics(clamped)
            .clip(CircleShape)
            .background(palette.hairline),
    ) {
        Box(
            modifier = Modifier
                .height(4.dp)
                .fillMaxWidth(clamped)
                .background(if (stalled) palette.secondary else palette.ink),
        )
    }
}
