package com.waiwai.openramble.ui.screens

import android.app.Activity
import android.view.WindowManager
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.ProgressBlocks
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.RecordBlock
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay

/**
 * First screen before the voice model is installed:
 * two words, one sentence, the download button, and the iconic red record block
 * already under the thumb (pressing either starts the download).
 */
@Composable
fun SetupScreen(
    setup: ModelSetup,
    onOpenGuide: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val phase by setup.phase.collectAsState()
    val pace = remember { DownloadPace() }
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    val context = LocalContext.current

    val isDownloading = phase is ModelPhase.Downloading || phase is ModelPhase.Verifying
    DisposableEffect(isDownloading) {
        val window = (context as? Activity)?.window
        if (isDownloading) {
            window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        onDispose {
            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    LaunchedEffect(phase) {
        when (val p = phase) {
            is ModelPhase.Downloading -> {
                val now = System.currentTimeMillis()
                nowMs = now
                pace.note(p.received, now)
            }
            else -> pace.reset()
        }
    }

    LaunchedEffect(isDownloading) {
        while (isDownloading) {
            delay(1_000L)
            nowMs = System.currentTimeMillis()
        }
    }

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 24.dp, vertical = 16.dp),
    ) {
        Spacer(Modifier.weight(1f))

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.widthIn(max = 320.dp),
        ) {
            Text(
                text = "say anything.",
                style = Bauspiel.Typography.display.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Text(
                text = "The voice model is downloaded once and stays on this phone.",
                style = Bauspiel.Typography.note.textStyle(),
                color = palette.grey,
                textAlign = TextAlign.Center,
            )

            Spacer(Modifier.height(12.dp))

            when (val p = phase) {
                ModelPhase.Checking, ModelPhase.Removing, is ModelPhase.Ready -> {
                    WritingDots(dotSize = 6.dp)
                }
                ModelPhase.Absent -> {
                    InkButton(
                        text = "download · ${DownloadPace.size(setup.byteCount)}",
                        onClick = { setup.download() },
                    )
                    Spacer(Modifier.height(4.dp))
                    QuietButton(text = "how it works", onClick = onOpenGuide)
                }
                is ModelPhase.Downloading -> {
                    val fraction = if (p.total > 0L) p.received.toFloat() / p.total.toFloat() else 0f
                    val stalled = pace.isStalled(nowMs)
                    val eta = if (stalled) "waiting for the network" else pace.left(p.total, nowMs)
                    ProgressBlocks(fraction = fraction, stalled = stalled)
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = DownloadPace.sizes(p.received, p.total),
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.grey,
                    )
                    if (eta != null) {
                        Text(
                            text = eta,
                            style = Bauspiel.Typography.meta.textStyle(),
                            color = palette.grey,
                        )
                    }
                    QuietButton(text = "cancel", onClick = { setup.cancelDownload() })
                }
                ModelPhase.Verifying -> {
                    WritingDots(dotSize = 6.dp)
                    Text(
                        text = "checking the model",
                        style = Bauspiel.Typography.smallLabel.textStyle(),
                        color = palette.ink,
                    )
                }
                is ModelPhase.Failed -> {
                    SignView(BauspielSign.NEEDS_YOU, size = 24.dp)
                    Text(
                        text = p.message,
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                        textAlign = TextAlign.Center,
                    )
                    if (!p.detail.isNullOrBlank()) {
                        Text(
                            text = p.detail,
                            style = Bauspiel.Typography.meta.textStyle(),
                            color = palette.grey,
                            textAlign = TextAlign.Center,
                        )
                    }
                    Spacer(Modifier.height(4.dp))
                    InkButton(text = "try again", onClick = { setup.download() })
                }
            }
        }

        Spacer(Modifier.weight(1f))

        RecordBlock(
            recording = false,
            onClick = {
                if (phase is ModelPhase.Absent || phase is ModelPhase.Failed) {
                    setup.download()
                }
            },
            enabled = phase is ModelPhase.Absent || phase is ModelPhase.Failed,
            modifier = Modifier.padding(bottom = 8.dp),
        )
    }
}
