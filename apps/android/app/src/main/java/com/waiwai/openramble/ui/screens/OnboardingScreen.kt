package com.waiwai.openramble.ui.screens

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.waiwai.openramble.AppContainer
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.FirstRun
import com.waiwai.openramble.model.FirstRunStep
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.Trial
import com.waiwai.openramble.model.TrialState
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.ui.components.Beside
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.ProgressBlocks
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.QuietReeds
import com.waiwai.openramble.ui.components.RecordBlock
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.pageEdge
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.balancedStyle
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle

/**
 * Three-screen first run on Android (`HANDOFF.md` §8):
 * 1. Welcome    — what Ramble is; "Get started" starts both downloads (speaker weights first).
 * 2. Your voice — teaches Voice Lock (skippable with "Not now") while the speech model downloads.
 * 3. Try it     — real dictation with inline download progress if waiting, Guide link, and "Done".
 */
@Composable
fun OnboardingScreen(
    container: AppContainer,
    isReplay: Boolean,
    initialStep: FirstRunStep? = null,
    requestedStep: FirstRunStep? = null,
    onConsumeRequestedStep: () -> Unit = {},
    onStepChanged: (FirstRunStep) -> Unit = {},
    onRequestRecordToggle: () -> Unit,
    onOpenAppSettings: () -> Unit,
    onFinish: () -> Unit,
) {
    val context = LocalContext.current
    val palette = BauspielPaletteCurrent
    val modelPhase by container.modelSetup.phase.collectAsState()
    val takes by container.takeStore.takes.collectAsState()
    val ui by container.dictation.ui.collectAsState()

    val hasMicAtStart = remember {
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
    }
    var step by rememberSaveable {
        mutableStateOf(
            if (isReplay) FirstRunStep.WELCOME
            else FirstRunStep.first(microphoneGranted = hasMicAtStart, savedStep = initialStep),
        )
    }
    var showsGuide by rememberSaveable { mutableStateOf(false) }
    val initialTakeIds = remember { takes.map { it.id }.toSet() }
    val totalMegabytes = remember(container.modelSetup.byteCount) {
        DownloadPace.megabytes(container.modelSetup.byteCount)
    }

    LaunchedEffect(step, isReplay) {
        if (!isReplay) onStepChanged(step)
    }

    LaunchedEffect(requestedStep) {
        if (requestedStep != null) {
            step = requestedStep
            showsGuide = false
            onConsumeRequestedStep()
        }
    }

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        if (FirstRun.resumesDownloadOnReturn(step, modelPhase)) {
            container.modelSetup.download()
        }
    }


    if (showsGuide) {
        BackHandler { showsGuide = false }
        GuideScreen(
            modelMegabytes = totalMegabytes,
            onClose = { showsGuide = false },
        )
        return
    }

    BackHandler(enabled = step.previous != null && !ui.isRecording) {
        step.previous?.let { prev ->
            if (step == FirstRunStep.YOUR_VOICE) container.dictation.resetVoiceLockTeachingUI()
            step = prev
        }
    }

    when (step) {
        FirstRunStep.WELCOME -> WelcomeStep(
            modelPhase = modelPhase,
            totalMegabytes = totalMegabytes,
            onGetStarted = {
                if (FirstRunStep.WELCOME.downloadsOnContinue(modelPhase)) {
                    container.modelSetup.download()
                }
                step = FirstRunStep.YOUR_VOICE
            },
            onRetryDownload = { container.modelSetup.download() },
        )

        FirstRunStep.YOUR_VOICE -> VoiceLockTeachingScreen(
            dictation = container.dictation,
            stepLabel = stringResource(R.string.first_run_step, FirstRunStep.YOUR_VOICE.number, FirstRunStep.count),
            downloadBanner = {
                FirstRunDownloadLine(
                    phase = modelPhase,
                    showReady = true,
                    onRetry = { container.modelSetup.download() },
                )
            },
            onOpenMicSettings = onOpenAppSettings,
            onBack = { step = FirstRunStep.WELCOME },
            onSkip = { step = FirstRunStep.TRY_IT },
            onCompleted = { step = FirstRunStep.TRY_IT },
        )

        FirstRunStep.TRY_IT -> TryItStep(
            modelPhase = modelPhase,
            isRecording = ui.isRecording,
            paused = ui.paused,
            liveDraft = ui.liveDraft,
            trial = Trial.of(ui.isRecording, takes, initialTakeIds),
            onBack = {
                if (!ui.isRecording) step = FirstRunStep.YOUR_VOICE
            },
            onToggleRecord = onRequestRecordToggle,
            onPause = container.dictation::pauseRecording,
            onResume = container.dictation::resumeRecording,
            onRetryDownload = { container.modelSetup.download() },
            onOpenGuide = { showsGuide = true },
            onDone = {
                // A paused take is finished, as the check beside the red block does on Home.
                if (ui.paused) container.dictation.stopAndTranscribe()
                if (!ui.isRecording || ui.paused) onFinish()
            },
        )
    }
}

/** A phone held sideways, or large letters: the page is taller than the screen, and scrolls as a whole. */
@Composable
@ReadOnlyComposable
private fun isLowPage(): Boolean {
    val screen = LocalConfiguration.current
    return screen.screenHeightDp / screen.fontScale < 480f
}

@Composable
private fun WelcomeStep(
    modelPhase: ModelPhase,
    totalMegabytes: Int,
    onGetStarted: () -> Unit,
    onRetryDownload: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val low = isLowPage()
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxSize()
            .background(palette.sheet)
            .statusBarsPadding()
            .navigationBarsPadding()
            .then(if (low) Modifier.verticalScroll(rememberScrollState()) else Modifier),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = pageEdge(), end = pageEdge(), top = if (low) 32.dp else 64.dp),
        ) {
            WholeWords(
                text = stringResource(R.string.first_run_motto),
                style = Bauspiel.Typography.display.textStyle(),
                color = palette.ink,
            )
            Text(
                text = stringResource(R.string.first_run_subtitle),
                style = Bauspiel.Typography.body.textStyle(),
                color = palette.secondary,
            )
        }

        QuietReeds((if (low) Modifier.height(96.dp) else Modifier.weight(1f)).fillMaxWidth())

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = pageEdge(), end = pageEdge(), top = 12.dp, bottom = 16.dp),
        ) {
            if (modelPhase is ModelPhase.Failed) {
                FirstRunDownloadLine(phase = modelPhase, showReady = false, onRetry = onRetryDownload)
            }
            InkButton(
                text = stringResource(R.string.first_run_get_started),
                onClick = onGetStarted,
                modifier = Modifier.fillMaxWidth(),
            )
            if (FirstRunStep.WELCOME.downloadsOnContinue(modelPhase)) {
                Text(
                    text = stringResource(R.string.first_run_download_note, totalMegabytes),
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.secondary,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

@Composable
private fun TryItStep(
    modelPhase: ModelPhase,
    isRecording: Boolean,
    paused: Boolean,
    liveDraft: String,
    trial: Trial,
    onBack: () -> Unit,
    onToggleRecord: () -> Unit,
    onPause: () -> Unit,
    onResume: () -> Unit,
    onRetryDownload: () -> Unit,
    onOpenGuide: () -> Unit,
    onDone: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val modelReady = modelPhase is ModelPhase.Ready
    val low = isLowPage()
    val scroll = Modifier.verticalScroll(rememberScrollState())

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxSize()
            .background(palette.sheet)
            .statusBarsPadding()
            .navigationBarsPadding()
            .then(if (low) scroll else Modifier)
            .padding(horizontal = pageEdge()),
    ) {
        PageBar(onBack, edge = 0.dp, enabled = !isRecording) {
            Text(
                text = stringResource(R.string.first_run_step, FirstRunStep.TRY_IT.number, FirstRunStep.count),
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.secondary,
            )
        }

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier
                .then(if (low) Modifier else Modifier.weight(1f).then(scroll))
                .fillMaxWidth()
                .padding(top = 12.dp),
        ) {
            WholeWords(
                text = stringResource(R.string.first_run_try_title),
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Text(
                text = stringResource(R.string.first_run_try_gesture),
                style = Bauspiel.Typography.body.balancedStyle(),
                color = palette.secondary,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 8.dp, bottom = 24.dp),
            )

            if (modelPhase is ModelPhase.Failed || modelPhase is ModelPhase.Absent) {
                // The line below says what is missing, and has the button for it.
            } else if (!modelReady) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier.padding(top = 16.dp, bottom = 32.dp),
                ) {
                    Text(
                        text = stringResource(R.string.first_run_almost_ready),
                        style = Bauspiel.Typography.heading.textStyle(),
                        color = palette.ink,
                    )
                    if (modelPhase is ModelPhase.Downloading && modelPhase.total > 0L) {
                        val frac = (modelPhase.received.toFloat() / modelPhase.total.toFloat()).coerceIn(0f, 1f)
                        ProgressBlocks(fraction = frac)
                    } else {
                        WritingDots()
                    }
                }
            } else {
                val cardText = when {
                    isRecording && liveDraft.isNotBlank() -> liveDraft
                    trial.state == TrialState.WRITTEN -> trial.text
                    else -> null
                }
                if (cardText != null) {
                    Column(
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(Bauspiel.Radius.pane))
                            .background(palette.well)
                            .border(1.dp, palette.hairline, RoundedCornerShape(Bauspiel.Radius.pane))
                            .padding(16.dp),
                    ) {
                        Text(
                            text = cardText,
                            style = Bauspiel.Typography.words.contentStyle(),
                            color = palette.ink,
                        )
                        if (!isRecording && trial.succeeded) {
                            Text(
                                text = stringResource(R.string.action_done),
                                style = Bauspiel.Typography.meta.textStyle(),
                                color = palette.secondary,
                            )
                        }
                    }
                }

                val missed = when (trial.state) {
                    TrialState.NOTHING_HEARD -> R.string.take_nothing_heard
                    TrialState.NOT_WRITTEN -> R.string.failure_not_written
                    TrialState.WRITING -> R.string.state_writing_now
                    else -> null
                }
                if (missed != null) {
                    Text(
                        text = stringResource(missed),
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }

                // The same block as on Home: hold and let go to pause, tap to stop.
                RecordBlock(
                    recording = isRecording && !paused,
                    paused = paused,
                    onClick = { if (paused) onResume() else onToggleRecord() },
                    onHoldRelease = onPause,
                    modifier = Modifier.padding(vertical = 16.dp),
                )
            }

            QuietButton(
                text = stringResource(R.string.first_run_see_all),
                onClick = onOpenGuide,
            )
        }

        FirstRunDownloadLine(
            phase = modelPhase,
            showReady = true,
            onRetry = onRetryDownload,
        )
        Spacer(Modifier.height(12.dp))
        InkButton(
            text = stringResource(R.string.action_done),
            enabled = !isRecording || paused,
            onClick = onDone,
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun FirstRunDownloadLine(
    phase: ModelPhase,
    showReady: Boolean,
    onRetry: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    when (phase) {
        is ModelPhase.Downloading -> {
            val pct = if (phase.total > 0L) ((phase.received * 100L) / phase.total).toInt().coerceIn(0, 100) else 0
            Text(
                text = if (phase.waiting) {
                    stringResource(R.string.setup_waiting_network)
                } else {
                    stringResource(R.string.first_run_downloading_pct, pct)
                },
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.secondary,
                textAlign = TextAlign.Center,
            )
        }
        ModelPhase.Verifying -> {
            Text(
                text = stringResource(R.string.first_run_checking_download),
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.secondary,
                textAlign = TextAlign.Center,
            )
        }
        is ModelPhase.Failed -> {
            Beside(
                words = {
                    Text(
                        text = stringResource(Wording.modelFailure(phase.reason)),
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.ink,
                    )
                },
            ) {
                SoftButton(
                    text = stringResource(R.string.action_try_again),
                    onClick = onRetry,
                )
            }
        }
        is ModelPhase.Ready -> {
            if (showReady) {
                Text(
                    text = stringResource(R.string.first_run_model_ready),
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.secondary,
                    textAlign = TextAlign.Center,
                )
            }
        }
        // Setup may resume on step two or three after a process restart.
        // Give the user a way to start again without returning to Welcome.
        ModelPhase.Absent -> SoftButton(
            text = stringResource(R.string.action_download),
            onClick = onRetry,
        )
        ModelPhase.Checking, ModelPhase.Removing -> Unit
    }
}

