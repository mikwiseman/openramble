package com.waiwai.openramble.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.WalkState
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.textStyle

private val OledBlack = Color(0xFF000000)
private val WalkMuteBg = Color(0xFF16181D)
private val WalkMuteBorder = Color(0xFF3A3D44)
private val WalkMutedActiveBg = Color(0xFF3A2C12)
private val WalkMutedActiveBorder = Color(0xFFF0B429)
private val WalkFlagRed = Color(0xFFE03C28)
private val WalkDonePaper = Color(0xFFF7F4EC)
private val WalkInk = Color(0xFF141414)

/**
 * Eyes-free OLED Pocket Walk Mode (#21): true OLED black canvas with 3 giant
 * Bauspiel blocks (Mute / Flag / Done) sized for no-look thumb operation.
 *
 * The tap that opens it starts the recording. The page never starts one by itself: when nothing records
 * it says so and offers Start.
 */
@Composable
fun WalkModeScreen(
    dictation: DictationController,
    onRequestStartRecording: () -> Unit,
    onExit: () -> Unit,
) {
    val ui by dictation.ui.collectAsState()
    val haptics = LocalHapticFeedback.current

    val state = WalkState.of(ui)

    Column(
        verticalArrangement = Arrangement.spacedBy(14.dp),
        modifier = Modifier
            .fillMaxSize()
            .background(OledBlack)
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 18.dp, vertical = 14.dp),
    ) {
        // Minimal OLED status header: live dot + elapsed timer + flag count.
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 4.dp, vertical = 4.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(10.dp)
                        .background(
                            when (state) {
                                WalkState.OFF -> WalkMuteBorder
                                WalkState.MUTED -> WalkMutedActiveBorder
                                WalkState.ON -> WalkFlagRed
                            },
                            CircleShape,
                        ),
                )
                Text(
                    text = when (state) {
                        WalkState.OFF -> stringResource(R.string.walk_not_recording)
                        WalkState.MUTED -> "MUTED · ${TimeFormatting.duration(ui.elapsedSec)}"
                        WalkState.ON -> "WALK · ${TimeFormatting.duration(ui.elapsedSec)}"
                    },
                    style = Bauspiel.Typography.timer.textStyle(),
                    color = WalkDonePaper,
                )
            }
            if (state != WalkState.OFF) {
                Text(
                    text = if (ui.activeFlags.isEmpty()) "0 FLAGS" else "${ui.activeFlags.size} FLAGS",
                    style = Bauspiel.Typography.smallLabel.textStyle(),
                    color = if (ui.activeFlags.isNotEmpty()) WalkFlagRed else Color(0xFF8D939C),
                )
            }
        }

        if (state == WalkState.OFF) {
            WalkBlock(
                title = stringResource(R.string.teach_start),
                subtitle = null,
                background = WalkFlagRed,
                border = WalkFlagRed,
                contentColor = Color.White,
                modifier = Modifier
                    .weight(2.3f)
                    .fillMaxWidth(),
                onClick = {
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    // Asked again at the tap: the button would end a recording begun elsewhere meanwhile.
                    if (!dictation.ui.value.isRecording) onRequestStartRecording()
                },
            )
            WalkBlock(
                title = stringResource(R.string.action_close),
                subtitle = null,
                background = WalkDonePaper,
                border = WalkDonePaper,
                contentColor = WalkInk,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
                onClick = {
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    onExit()
                },
            )
            return@Column
        }

        // Block 1: MUTE / RESUME
        WalkBlock(
            title = if (ui.paused) "RESUME" else "MUTE",
            subtitle = if (ui.paused) "Mic paused · tap to keep walking" else "Pause mic without ending take",
            background = if (ui.paused) WalkMutedActiveBg else WalkMuteBg,
            border = if (ui.paused) WalkMutedActiveBorder else WalkMuteBorder,
            contentColor = WalkDonePaper,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            onClick = {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                if (ui.paused) {
                    dictation.resumeRecording()
                } else {
                    dictation.pauseRecording()
                }
            },
        )

        // Block 2: FLAG (giant vermilion Moment Flag block)
        val lastFlagLabel = ui.activeFlags.lastOrNull()?.let { "Last flag at ${it.timestampLabel()}" }
            ?: "Drop red marker on timeline"
        WalkBlock(
            title = if (ui.activeFlags.isEmpty()) "FLAG" else "FLAG (${ui.activeFlags.size})",
            subtitle = lastFlagLabel,
            background = WalkFlagRed,
            border = WalkFlagRed,
            contentColor = Color.White,
            modifier = Modifier
                .weight(1.3f)
                .fillMaxWidth(),
            onClick = {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                dictation.dropMomentFlag()
            },
        )

        // Block 3: DONE (high-contrast paper block)
        WalkBlock(
            title = "DONE",
            subtitle = "Stop & transcribe locally",
            background = WalkDonePaper,
            border = WalkDonePaper,
            contentColor = WalkInk,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            onClick = {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                dictation.stopAndTranscribe()
                onExit()
            },
        )
    }
}

@Composable
private fun WalkBlock(
    title: String,
    subtitle: String?,
    background: Color,
    border: Color,
    contentColor: Color,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(24.dp)
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .clip(shape)
            .background(background)
            .border(2.dp, border, shape)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(24.dp),
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = title,
                style = Bauspiel.Typography.display.textStyle(),
                color = contentColor,
            )
            if (subtitle != null) {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = subtitle,
                    style = Bauspiel.Typography.note.textStyle(),
                    color = contentColor.copy(alpha = 0.78f),
                )
            }
        }
    }
}
