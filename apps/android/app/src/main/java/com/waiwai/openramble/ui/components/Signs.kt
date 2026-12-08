package com.waiwai.openramble.ui.components

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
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
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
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
import kotlin.math.PI
import kotlin.math.sin

enum class BauspielSign {
    DONE,
    NEEDS_YOU,
    RECORD,
    STOP,
    SKYLINE,
    DOTS,
}

@Composable
fun SignView(
    sign: BauspielSign,
    modifier: Modifier = Modifier,
    size: Dp = 20.dp,
) {
    val res = when (sign) {
        BauspielSign.DONE -> if (size <= 16.dp) R.drawable.bs_sg_done_16 else R.drawable.bs_sg_done
        BauspielSign.NEEDS_YOU -> if (size <= 16.dp) R.drawable.bs_sg_need_16 else R.drawable.bs_sg_need
        BauspielSign.RECORD -> if (size <= 16.dp) R.drawable.bs_sg_rec_16 else R.drawable.bs_sg_rec
        BauspielSign.STOP -> if (size <= 16.dp) R.drawable.bs_sg_stop_16 else R.drawable.bs_sg_stop
        BauspielSign.SKYLINE -> if (size <= 16.dp) R.drawable.bs_sg_sky_16 else R.drawable.bs_sg_sky
        BauspielSign.DOTS -> if (size <= 16.dp) R.drawable.bs_sg_dots_16 else R.drawable.bs_sg_dots
    }
    Image(
        painter = painterResource(res),
        contentDescription = null,
        modifier = modifier.size(size),
    )
}

/**
 * Three blue Bauspiel writing dots hopping left-to-right in a 900 ms loop.
 */
@Composable
fun WritingDots(
    modifier: Modifier = Modifier,
    dotSize: Dp = 6.dp,
) {
    val palette = BauspielPaletteCurrent
    val transition = rememberInfiniteTransition(label = "writingDots")
    val phase by transition.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(
            animation = tween(Bauspiel.Motion.Ms.dotsLoop, easing = LinearEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "dotsPhase",
    )

    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(dotSize * 0.75f),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (i in 0 until 3) {
            val local = ((phase * 3f) - i).coerceIn(0f, 1f)
            val hop = if (local > 0f && local < 1f) sin(local * PI).toFloat() else 0f
            val yOffset = -Bauspiel.Motion.dotsHopHeight * hop
            Box(
                modifier = Modifier
                    .offset(y = yOffset)
                    .size(dotSize)
                    .clip(CircleShape)
                    .background(palette.blue),
            )
        }
    }
}

/**
 * Live 5-column × 5-row red block meter representing the user's voice.
 */
@Composable
fun SkylineView(
    heights: List<Int>,
    modifier: Modifier = Modifier,
    blockSize: Dp = 8.dp,
    gap: Dp = 3.dp,
) {
    val palette = BauspielPaletteCurrent
    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(gap),
        verticalAlignment = Alignment.Bottom,
    ) {
        for (col in 0 until Skyline.COLUMNS) {
            val h = heights.getOrElse(col) { 1 }.coerceIn(1, Skyline.ROWS)
            Column(
                verticalArrangement = Arrangement.spacedBy(gap, Alignment.Bottom),
                modifier = Modifier.height(blockSize * Skyline.ROWS + gap * (Skyline.ROWS - 1)),
            ) {
                for (row in Skyline.ROWS downTo 1) {
                    val active = row <= h
                    Box(
                        modifier = Modifier
                            .size(blockSize)
                            .clip(RoundedCornerShape(Bauspiel.Radius.small))
                            .background(if (active) palette.red else palette.soft.copy(alpha = 0.35f)),
                    )
                }
            }
        }
    }
}

/**
 * Copies text with haptic confirmation and swaps the copy icon to the green done sign for 1 second.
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
                .clip(RoundedCornerShape(Bauspiel.Radius.block))
                .background(palette.soft),
        ) {
            AnimatedContent(
                targetState = copied,
                transitionSpec = {
                    (fadeIn(tween(120)) + scaleIn(tween(150), initialScale = Bauspiel.Motion.doneScale)) togetherWith
                        fadeOut(tween(100))
                },
                label = "copyBlock",
            ) { isDone ->
                if (isDone) {
                    SignView(BauspielSign.DONE, size = 20.dp)
                } else {
                    Icon(
                        painter = painterResource(R.drawable.bs_ic_copy),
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
            .defaultMinSize(minHeight = Bauspiel.Size.capsuleHeight)
            .clip(RoundedCornerShape(Bauspiel.Size.capsuleRadius))
            .background(palette.ink)
            .clickable(onClick = onDismiss)
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        when (notice) {
            Notice.Copied -> {
                SignView(BauspielSign.DONE, size = 16.dp)
                Text(
                    text = labelResource(R.string.action_copied),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
            }
            Notice.Kept -> {
                SignView(BauspielSign.DONE, size = 16.dp)
                Text(
                    text = labelResource(R.string.state_kept),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
            }
            Notice.MicrophoneDenied -> {
                SignView(BauspielSign.NEEDS_YOU, size = 16.dp)
                Text(
                    text = labelResource(R.string.notice_microphone_off),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
                if (onAction != null && actionLabel != null) {
                    Spacer(Modifier.width(4.dp))
                    Text(
                        text = labelCase(actionLabel),
                        style = Bauspiel.Typography.labelCompact.textStyle(),
                        color = palette.yellow,
                        modifier = Modifier.clickable(onClick = onAction),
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
                SignView(BauspielSign.NEEDS_YOU, size = 16.dp)
                Text(
                    text = notice.text,
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.onInk,
                )
            }
        }
    }
}
