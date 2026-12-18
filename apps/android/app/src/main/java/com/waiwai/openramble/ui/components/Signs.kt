package com.waiwai.openramble.ui.components

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.model.Skyline
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay

enum class BauspielSign {
    DONE,
    NEEDS_YOU,
    RECORD,
    SKYLINE,
    DOTS,
}

@Composable
fun SignView(
    sign: BauspielSign,
    modifier: Modifier = Modifier,
    size: Dp = 20.dp,
    tint: Color = BauspielPaletteCurrent.ink,
) {
    val res = when (sign) {
        BauspielSign.DONE -> if (size <= 16.dp) R.drawable.bs_sg_done_16 else R.drawable.bs_sg_done
        BauspielSign.NEEDS_YOU -> R.drawable.bs_sg_need
        BauspielSign.RECORD -> R.drawable.bs_sg_rec
        BauspielSign.SKYLINE -> R.drawable.bs_sg_sky
        BauspielSign.DOTS -> R.drawable.bs_sg_dots
    }
    Icon(
        painter = painterResource(res),
        contentDescription = null,
        modifier = modifier.size(size),
        tint = tint,
    )
}

@Composable
fun WritingDots(modifier: Modifier = Modifier, dotSize: Dp = 6.dp) =
    SignView(BauspielSign.DOTS, modifier, size = dotSize * 4)

/** Fold the five audio samples into three bars, keeping the centre peak. */
@Composable
fun SkylineView(
    heights: List<Int>,
    modifier: Modifier = Modifier,
    size: Dp = 48.dp,
) {
    val live = BauspielPaletteCurrent.live
    if (!android.animation.ValueAnimator.areAnimatorsEnabled()) {
        SignView(BauspielSign.SKYLINE, modifier, size, tint = live)
        return
    }
    Canvas(modifier.size(size)) {
        val unit = this.size.minDimension / 8f
        for (i in 0..2) {
            val h = voiceBarHeight(heights, i) * unit
            drawRoundRect(
                live,
                topLeft = Offset(i * 3f * unit, (this.size.height - h) / 2),
                size = Size(2 * unit, h),
                cornerRadius = CornerRadius(unit),
            )
        }
    }
}

internal fun voiceBarHeight(heights: List<Int>, index: Int): Float {
    fun sample(i: Int) = heights.getOrElse(i) { 1 }
    val peak = when (index) {
        0 -> maxOf(sample(0), sample(1))
        1 -> sample(2)
        else -> maxOf(sample(3), sample(4))
    }.coerceIn(1, Skyline.ROWS)
    return 2f + 6f * (peak - 1) / (Skyline.ROWS - 1)
}

/**
 * Copies text with haptic confirmation and swaps the copy icon to the done sign for 1 second.
 */
@Composable
fun CopyBlock(
    onCopy: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    val haptics = LocalHapticFeedback.current
    var copied by remember { mutableStateOf(false) }
    val description = stringResource(if (copied) R.string.action_copied else R.string.action_copy)

    LaunchedEffect(copied) {
        if (copied) {
            delay(Bauspiel.Motion.Ms.copiedHold.toLong())
            copied = false
        }
    }

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(Bauspiel.Size.target)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                role = Role.Button,
                onClick = {
                    haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    onCopy()
                    copied = true
                },
            )
            .semantics { contentDescription = description },
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(Bauspiel.Size.iconBlock)
                .clip(CircleShape)
                .background(palette.soft),
        ) {
            AnimatedContent(
                targetState = copied,
                transitionSpec = {
                    fadeIn(tween(180)) togetherWith fadeOut(tween(120))
                },
                label = "copyBlock",
            ) { isDone ->
                if (isDone) {
                    SignView(BauspielSign.DONE, size = 20.dp)
                } else {
                    Icon(
                        painter = painterResource(R.drawable.bs_il_copy),
                        contentDescription = null,
                        tint = palette.ink,
                        modifier = Modifier.size(Bauspiel.Size.icon),
                    )
                }
            }
        }
    }
}

@Composable
fun NoticeCapsule(
    notice: Notice,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
    onAction: (() -> Unit)? = null,
    actionLabel: String? = null,
) {
    val palette = BauspielPaletteCurrent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier
            .defaultMinSize(minHeight = Bauspiel.Size.target)
            .semantics { liveRegion = LiveRegionMode.Polite }
            .clip(RoundedCornerShape(Bauspiel.Size.capsuleRadius))
            .background(palette.ink)
            .clickable(onClick = onDismiss)
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        when (notice) {
            Notice.Copied -> {
                SignView(BauspielSign.DONE, size = 16.dp, tint = palette.onInk)
                Text(
                    text = labelResource(R.string.action_copied),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
            }
            Notice.DiscardUndo -> {
                Text(
                    text = labelResource(R.string.notice_discarded),
                    modifier = Modifier.weight(1f, fill = false),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
                if (onAction != null && actionLabel != null) {
                    Spacer(Modifier.width(4.dp))
                    Text(
                        text = labelCase(actionLabel),
                        style = Bauspiel.Typography.labelCompact.textStyle(),
                        color = palette.ink,
                        modifier = Modifier
                            .background(palette.page, CircleShape)
                            .clickable(onClick = onAction)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    )
                }
            }
            Notice.MicrophoneDenied -> {
                SignView(BauspielSign.NEEDS_YOU, size = 16.dp, tint = palette.onInk)
                Text(
                    text = labelResource(R.string.notice_microphone_off),
                    modifier = Modifier.weight(1f, fill = false),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
                if (onAction != null && actionLabel != null) {
                    Spacer(Modifier.width(4.dp))
                    Text(
                        text = labelCase(actionLabel),
                        style = Bauspiel.Typography.labelCompact.textStyle(),
                        color = palette.ink,
                        modifier = Modifier
                            .background(palette.page, CircleShape)
                            .clickable(onClick = onAction)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    )
                }
            }
            is Notice.Message -> {
                Text(
                    text = notice.text,
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
            }
            is Notice.Error -> {
                SignView(BauspielSign.NEEDS_YOU, size = 16.dp, tint = palette.onInk)
                Text(
                    text = notice.text,
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
            }
        }
    }
}
