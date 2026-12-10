package com.waiwai.openramble.ui.screens

import android.app.Activity
import android.view.WindowManager
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.ProgressBlocks
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.RecordBlock
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay

/**
 * The screen for a speech model that is missing after the first run (it was
 * removed in Settings): two words, one sentence, the download button, and the
 * iconic red record block already under the thumb (pressing either starts the
 * download). A fresh install gets its model inside the first run instead.
 */
@Composable
fun SetupScreen(
    setup: ModelSetup,
    onOpenGuide: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val phase by setup.phase.collectAsState()
    val downloadLabel = stringResource(R.string.setup_download, DownloadPace.megabytes(setup.byteCount))

    KeepScreenOn(phase is ModelPhase.Downloading || phase is ModelPhase.Verifying)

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
                text = labelResource(R.string.home_empty_title),
                style = Bauspiel.Typography.display.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Text(
                text = stringResource(R.string.setup_note),
                style = Bauspiel.Typography.note.textStyle(),
                color = palette.grey,
                textAlign = TextAlign.Center,
            )

            Spacer(Modifier.height(12.dp))

            ModelProgress(phase)
            when (phase) {
                ModelPhase.Absent -> {
                    InkButton(
                        text = downloadLabel,
                        onClick = { setup.download() },
                    )
                    Spacer(Modifier.height(4.dp))
                    QuietButton(text = stringResource(R.string.guide_title), onClick = onOpenGuide)
                }
                is ModelPhase.Downloading -> {
                    QuietButton(text = stringResource(R.string.action_cancel), onClick = { setup.cancelDownload() })
                }
                is ModelPhase.Failed -> {
                    Spacer(Modifier.height(4.dp))
                    InkButton(text = stringResource(R.string.action_try_again), onClick = { setup.download() })
                }
                ModelPhase.Checking, ModelPhase.Removing, ModelPhase.Verifying, is ModelPhase.Ready -> Unit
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
            contentDesc = downloadLabel,
            modifier = Modifier.padding(bottom = 8.dp),
        )
    }
}

/**
 * Where the speech model stands, shared by this screen and the first run:
 * blue blocks, megabytes and the time left while it downloads, the check
 * after it, or what went wrong. Nothing while it is absent.
 */
@Composable
fun ModelProgress(
    phase: ModelPhase,
    modifier: Modifier = Modifier,
    horizontalAlignment: Alignment.Horizontal = Alignment.CenterHorizontally,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val pace = remember { DownloadPace() }
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    val isDownloading = phase is ModelPhase.Downloading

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

    val textAlign = if (horizontalAlignment == Alignment.CenterHorizontally) TextAlign.Center else TextAlign.Start
    Column(
        horizontalAlignment = horizontalAlignment,
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier,
    ) {
        when (phase) {
            ModelPhase.Absent -> Unit
            ModelPhase.Checking, ModelPhase.Removing, is ModelPhase.Ready -> {
                WritingDots(dotSize = 6.dp)
            }
            is ModelPhase.Downloading -> {
                val fraction = if (phase.total > 0L) phase.received.toFloat() / phase.total.toFloat() else 0f
                val stalled = pace.isStalled(nowMs)
                val eta = if (stalled) {
                    stringResource(R.string.setup_waiting_network)
                } else {
                    pace.minutesLeft(phase.total, nowMs)?.let { Wording.minutesLeft(context.resources, it) }
                }
                ProgressBlocks(fraction = fraction, stalled = stalled)
                Column(horizontalAlignment = horizontalAlignment) {
                    Text(
                        text = stringResource(
                            R.string.setup_progress,
                            DownloadPace.megabytesReceived(phase.received),
                            DownloadPace.megabytes(phase.total),
                        ),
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
                }
            }
            ModelPhase.Verifying -> {
                WritingDots(dotSize = 6.dp)
                Text(
                    text = labelResource(R.string.setup_checking),
                    style = Bauspiel.Typography.smallLabel.textStyle(),
                    color = palette.ink,
                )
            }
            is ModelPhase.Failed -> {
                SignView(BauspielSign.NEEDS_YOU, size = 24.dp)
                Text(
                    text = stringResource(Wording.modelFailure(phase.reason)),
                    style = Bauspiel.Typography.body.textStyle(),
                    color = palette.ink,
                    textAlign = textAlign,
                )
            }
        }
    }
}

/** Keeps the screen awake while [active]: a phone that sleeps mid-download pauses it. */
@Composable
fun KeepScreenOn(active: Boolean) {
    val context = LocalContext.current
    DisposableEffect(active) {
        val window = (context as? Activity)?.window
        if (active) {
            window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        onDispose {
            if (active) {
                window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }
}
