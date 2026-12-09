package com.waiwai.openramble.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle

private val BlockShape = RoundedCornerShape(Bauspiel.Radius.block)

@Composable
fun InkButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    wide: Boolean = false,
    enabled: Boolean = true,
) {
    val palette = BauspielPaletteCurrent
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val travel by animateDpAsState(
        targetValue = if (pressed && enabled) Bauspiel.Motion.flatTravel else 0.dp,
        animationSpec = tween(
            durationMillis = if (pressed) Bauspiel.Motion.Ms.press else Bauspiel.Motion.Ms.release,
            easing = if (pressed) Bauspiel.Motion.Curves.pressIn else Bauspiel.Motion.Curves.spring,
        ),
        label = "inkPress",
    )
    val bg = when {
        !enabled -> Color.Transparent
        pressed -> palette.ink3
        else -> palette.ink
    }
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .offset(y = travel)
            .then(if (wide) Modifier.fillMaxWidth() else Modifier)
            .defaultMinSize(
                minWidth = Bauspiel.Size.buttonMinWidth,
                minHeight = if (wide) Bauspiel.Size.controlWide else Bauspiel.Size.control,
            )
            .clip(BlockShape)
            .background(bg)
            .clickable(
                enabled = enabled,
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .padding(horizontal = if (wide) 24.dp else Bauspiel.Size.buttonPadding),
    ) {
        Text(
            text = labelCase(text),
            style = Bauspiel.Typography.label.textStyle(),
            color = if (enabled) palette.onInk else palette.grey,
            maxLines = 2,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
fun SoftButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    wide: Boolean = false,
    enabled: Boolean = true,
) {
    val palette = BauspielPaletteCurrent
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val travel by animateDpAsState(
        targetValue = if (pressed && enabled) Bauspiel.Motion.flatTravel else 0.dp,
        animationSpec = tween(
            durationMillis = if (pressed) Bauspiel.Motion.Ms.press else Bauspiel.Motion.Ms.release,
            easing = if (pressed) Bauspiel.Motion.Curves.pressIn else Bauspiel.Motion.Curves.spring,
        ),
        label = "softPress",
    )
    val bg = when {
        !enabled -> palette.soft.copy(alpha = 0.45f)
        pressed -> palette.soft3
        else -> palette.soft
    }
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .offset(y = travel)
            .then(if (wide) Modifier.fillMaxWidth() else Modifier)
            .defaultMinSize(
                minWidth = Bauspiel.Size.buttonMinWidth,
                minHeight = if (wide) Bauspiel.Size.controlWide else Bauspiel.Size.control,
            )
            .clip(BlockShape)
            .background(bg)
            .clickable(
                enabled = enabled,
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .padding(horizontal = if (wide) 24.dp else Bauspiel.Size.buttonPadding),
    ) {
        Text(
            text = labelCase(text),
            style = Bauspiel.Typography.label.textStyle(),
            color = if (enabled) palette.ink else palette.grey,
            maxLines = 2,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
fun QuietButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val palette = BauspielPaletteCurrent
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val travel by animateDpAsState(
        targetValue = if (pressed && enabled) Bauspiel.Motion.flatTravel else 0.dp,
        animationSpec = tween(
            durationMillis = if (pressed) Bauspiel.Motion.Ms.press else Bauspiel.Motion.Ms.release,
            easing = if (pressed) Bauspiel.Motion.Curves.pressIn else Bauspiel.Motion.Curves.spring,
        ),
        label = "quietPress",
    )
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .offset(y = travel)
            .defaultMinSize(minHeight = Bauspiel.Size.control)
            .clip(BlockShape)
            .background(if (pressed && enabled) palette.soft2 else Color.Transparent)
            .clickable(
                enabled = enabled,
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .padding(horizontal = Bauspiel.Size.quietPadding),
    ) {
        Column(
            modifier = Modifier.width(IntrinsicSize.Max),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                text = labelCase(text),
                style = Bauspiel.Typography.label.textStyle(),
                color = if (enabled) palette.ink else palette.grey,
                maxLines = 1,
            )
            Spacer(Modifier.height(2.dp))
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Bauspiel.Line.quietUnderline)
                    .background(if (enabled) palette.ink else Color.Transparent),
            )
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
    val travel by animateDpAsState(
        targetValue = if (pressed && enabled) Bauspiel.Motion.flatTravel else 0.dp,
        animationSpec = tween(if (pressed) Bauspiel.Motion.Ms.press else Bauspiel.Motion.Ms.release),
        label = "iconBlockPress",
    )
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(Bauspiel.Size.target)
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
                .offset(y = travel)
                .size(Bauspiel.Size.iconBlock)
                .clip(BlockShape)
                .background(if (pressed && enabled) palette.soft3 else palette.soft),
        ) {
            Icon(
                painter = painterResource(iconRes),
                contentDescription = null,
                tint = tint ?: if (enabled) palette.ink else palette.grey,
                modifier = Modifier.size(Bauspiel.Size.icon),
            )
        }
    }
}

@Composable
fun CircleActionButton(
    @DrawableRes iconRes: Int,
    contentDesc: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    diameter: Dp = 52.dp,
) {
    val palette = BauspielPaletteCurrent
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val travel by animateDpAsState(
        targetValue = if (pressed) Bauspiel.Motion.flatTravel else 0.dp,
        animationSpec = tween(if (pressed) Bauspiel.Motion.Ms.press else Bauspiel.Motion.Ms.release),
        label = "circlePress",
    )
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .offset(y = travel)
            .size(diameter)
            .clip(CircleShape)
            .background(if (pressed) palette.soft3 else palette.soft)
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

/**
 * The iconic red Bauspiel record/stop block with its 3D rim.
 * Circle (84dp, rim 6dp) when idle -> rounded square (72dp, radius 6dp, rim 5dp) while recording.
 */
@Composable
fun RecordBlock(
    recording: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    contentDesc: String? = null,
) {
    val palette = BauspielPaletteCurrent
    val description = contentDesc
        ?: stringResource(if (recording) R.string.record_stop else R.string.record_start)
    val haptics = LocalHapticFeedback.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()

    val side by animateDpAsState(
        targetValue = if (recording) Bauspiel.Size.stop else Bauspiel.Size.record,
        animationSpec = tween(Bauspiel.Motion.Ms.move, easing = Bauspiel.Motion.Curves.spring),
        label = "recordSide",
    )
    val corner by animateDpAsState(
        targetValue = if (recording) Bauspiel.Size.stopRadius else Bauspiel.Size.record / 2,
        animationSpec = tween(Bauspiel.Motion.Ms.move, easing = Bauspiel.Motion.Curves.spring),
        label = "recordCorner",
    )
    val rim by animateDpAsState(
        targetValue = if (recording) Bauspiel.Size.stopRim else Bauspiel.Size.recordRim,
        animationSpec = tween(Bauspiel.Motion.Ms.move, easing = Bauspiel.Motion.Curves.spring),
        label = "recordRim",
    )
    val faceOffset by animateDpAsState(
        targetValue = if (pressed && enabled) rim else 0.dp,
        animationSpec = tween(
            durationMillis = if (pressed) Bauspiel.Motion.Ms.press else Bauspiel.Motion.Ms.release,
            easing = if (pressed) Bauspiel.Motion.Curves.pressIn else Bauspiel.Motion.Curves.spring,
        ),
        label = "recordPress",
    )
    val shape = RoundedCornerShape(corner)
    val outerHeight = Bauspiel.Size.record + Bauspiel.Size.recordRim

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(width = Bauspiel.Size.record, height = outerHeight)
            .clickable(
                enabled = enabled,
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = {
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    onClick()
                },
            )
            .semantics { contentDescription = description },
    ) {
        // 3D rim below face
        Box(
            modifier = Modifier
                .offset(y = rim)
                .size(side)
                .clip(shape)
                .background(palette.redRim),
        )
        // Top face
        Box(
            modifier = Modifier
                .offset(y = faceOffset)
                .size(side)
                .clip(shape)
                .background(palette.red),
        )
    }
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
    val lineColor by animateColorAsState(
        targetValue = if (focused) palette.ink else palette.grey,
        animationSpec = tween(Bauspiel.Motion.Ms.quick),
        label = "fieldLineColor",
    )
    val lineHeight by animateDpAsState(
        targetValue = if (focused) Bauspiel.Line.fieldFocus else Bauspiel.Line.field,
        animationSpec = tween(Bauspiel.Motion.Ms.quick),
        label = "fieldLineHeight",
    )

    Column(modifier = modifier.fillMaxWidth()) {
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = singleLine,
            maxLines = maxLines,
            textStyle = Bauspiel.Typography.body.contentStyle().copy(color = palette.ink),
            cursorBrush = SolidColor(palette.ink),
            keyboardOptions = keyboardOptions,
            keyboardActions = keyboardActions,
            modifier = Modifier
                .fillMaxWidth()
                .onFocusChanged { focused = it.isFocused }
                .padding(vertical = 10.dp),
            decorationBox = { inner ->
                if (value.isEmpty()) {
                    Text(
                        text = placeholder,
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.grey,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                inner()
            },
        )
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(lineHeight)
                .background(lineColor),
        )
    }
}

@Composable
fun BauspielSwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    contentDesc: String = "",
) {
    val palette = BauspielPaletteCurrent
    val trackColor by animateColorAsState(
        targetValue = if (checked) palette.ink else palette.soft,
        animationSpec = tween(Bauspiel.Motion.Ms.slide),
        label = "switchTrack",
    )
    val knobSize = Bauspiel.Size.switchHeight - Bauspiel.Size.switchInset * 2
    val travel = Bauspiel.Size.switchWidth - knobSize - Bauspiel.Size.switchInset * 2
    val knobX by animateDpAsState(
        targetValue = if (checked) travel else 0.dp,
        animationSpec = tween(Bauspiel.Motion.Ms.slide, easing = Bauspiel.Motion.Curves.out),
        label = "switchKnob",
    )

    Box(
        contentAlignment = Alignment.CenterStart,
        modifier = modifier
            .size(Bauspiel.Size.switchWidth, Bauspiel.Size.switchHeight)
            .clip(BlockShape)
            .background(trackColor)
            .clickable(
                role = Role.Switch,
                onClick = { onCheckedChange(!checked) },
            )
            .semantics { if (contentDesc.isNotEmpty()) contentDescription = contentDesc }
            .padding(Bauspiel.Size.switchInset),
    ) {
        Box(
            modifier = Modifier
                .offset(x = knobX)
                .size(knobSize)
                .clip(RoundedCornerShape(Bauspiel.Radius.small))
                .background(if (checked) palette.onInk else palette.page),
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
            .background(palette.soft)
            .padding(Bauspiel.Size.trayInset),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        options.forEachIndexed { idx, label ->
            val selected = idx == selectedIndex
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .height(Bauspiel.Size.segment)
                    .clip(BlockShape)
                    .background(if (selected) palette.page else Color.Transparent)
                    .then(
                        if (selected) {
                            Modifier.border(Bauspiel.Line.segmentEdge, palette.edge, BlockShape)
                        } else {
                            Modifier
                        },
                    )
                    .clickable(role = Role.Tab) { onSelect(idx) }
                    .padding(horizontal = Bauspiel.Size.segmentPadding),
            ) {
                Text(
                    text = labelCase(label),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = if (selected) palette.ink else palette.grey,
                    maxLines = 1,
                )
            }
        }
    }
}

/**
 * Discrete Bauspiel progress blocks: fill left-to-right in blue, turning grey if stalled.
 */
@Composable
fun ProgressBlocks(
    fraction: Float,
    modifier: Modifier = Modifier,
    count: Int = 10,
    stalled: Boolean = false,
) {
    val palette = BauspielPaletteCurrent
    val clamped = fraction.coerceIn(0f, 1f)
    val filled = (clamped * count).toInt()
    val fillColor = if (stalled) palette.grey else palette.blue

    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(Bauspiel.Size.progressGap),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (i in 0 until count) {
            Box(
                modifier = Modifier
                    .size(Bauspiel.Size.progressBlock)
                    .clip(RoundedCornerShape(Bauspiel.Radius.small))
                    .background(if (i < filled) fillColor else palette.soft3),
            )
        }
    }
}
