package com.waiwai.openramble.ui.components

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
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
import androidx.compose.foundation.layout.widthIn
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
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay

enum class BauspielSign {
    DONE,
    NEEDS_YOU,
    RECORD,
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
    val sign = when (notice) {
        Notice.Copied -> BauspielSign.DONE
        Notice.MicrophoneDenied, is Notice.Error -> BauspielSign.NEEDS_YOU
        Notice.DiscardUndo, Notice.DeleteUndo, is Notice.Message -> null
    }
    val text = when (notice) {
        Notice.Copied -> labelResource(R.string.action_copied)
        Notice.DiscardUndo -> labelResource(R.string.notice_discarded)
        Notice.DeleteUndo -> labelResource(R.string.take_deleted)
        Notice.MicrophoneDenied -> labelResource(R.string.notice_microphone_off)
        is Notice.Message -> notice.text
        is Notice.Error -> notice.text
    }
    Beside(
        gap = 12.dp,
        modifier = modifier
            .widthIn(max = PAGE_WIDTH)
            .defaultMinSize(minHeight = Bauspiel.Size.target)
            .semantics { liveRegion = LiveRegionMode.Polite }
            .clip(RoundedCornerShape(Bauspiel.Size.capsuleRadius))
            .background(palette.ink)
            .clickable(onClick = onDismiss)
            .padding(horizontal = 16.dp, vertical = 8.dp),
        words = {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (sign != null) SignView(sign, size = 16.dp, tint = palette.onInk)
                Text(text = text, style = Bauspiel.Typography.labelCompact.textStyle(), color = palette.onInk)
            }
        },
        other = {
            if (onAction != null && actionLabel != null) {
                Text(
                    text = labelCase(actionLabel),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.ink,
                    textAlign = TextAlign.Center,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(palette.page)
                        .clickable(role = Role.Button, onClick = onAction)
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                )
            }
        },
    )
}
