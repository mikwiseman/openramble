package com.waiwai.openramble.ui.screens

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.ModelFailure
import com.waiwai.openramble.model.ReedField
import com.waiwai.openramble.model.VoiceLockTeachingFeedback
import com.waiwai.openramble.model.VoiceLockTeachingPhase
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.ui.components.FittingText
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.Reeds
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.lettersEndAtEdge
import com.waiwai.openramble.ui.components.pageEdge
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.balancedStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay

/**
 * Active Voice Lock teaching screen (`HANDOFF.md` §7.4), shared between
 * Settings ("Teach" / "Teach again"), Stage chip, and Screen 2 of First Run.
 */
@Composable
fun VoiceLockTeachingScreen(
    dictation: DictationController,
    stepLabel: String? = null,
    speakerDownloading: Boolean = false,
    speakerFailure: ModelFailure? = null,
    onDownloadSpeakerModel: (() -> Unit)? = null,
    downloadBanner: (@Composable () -> Unit)? = null,
    onOpenMicSettings: () -> Unit,
    onBack: () -> Unit,
    onSkip: () -> Unit,
    onCompleted: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val teaching by dictation.teachingState.collectAsState()

    val micLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            dictation.startVoiceLockTeaching()
        } else {
            dictation.markVoiceLockTeachingMicDenied()
        }
    }

    val activity = LocalActivity.current
    DisposableEffect(Unit) {
        // Turning the phone redraws the page and does not end the lesson.
        onDispose {
            if (activity?.isChangingConfigurations != true) dictation.resetVoiceLockTeachingUI()
        }
    }

    LaunchedEffect(teaching.phase) {
        if (teaching.phase == VoiceLockTeachingPhase.COMPLETED) {
            delay(1200L)
            dictation.resetVoiceLockTeachingUI()
            onCompleted()
        }
    }

    // In the order of the Mac.
    val readAloudLines = listOf(
        R.string.teach_line_3,
        R.string.teach_line_4,
        R.string.teach_line_1,
        R.string.teach_line_2,
    )

    val isListening = teaching.phase == VoiceLockTeachingPhase.LISTENING
    val isCompleted = teaching.phase == VoiceLockTeachingPhase.COMPLETED
    val isMicDenied = teaching.phase == VoiceLockTeachingPhase.MICROPHONE_DENIED

    val rawProgress = if (isCompleted) {
        1f
    } else if (teaching.requiredSeconds > 0.0) {
        (teaching.enrolledSeconds / teaching.requiredSeconds).toFloat().coerceIn(0f, 1f)
    } else {
        0f
    }
    val animatedProgress by animateFloatAsState(
        targetValue = rawProgress,
        animationSpec = tween(durationMillis = 200),
        label = "voice_lock_ring",
    )

    val feedbackRes = when {
        isMicDenied -> R.string.teach_mic_denied
        teaching.feedback == VoiceLockTeachingFeedback.TOO_QUIET -> R.string.teach_too_quiet
        teaching.feedback == VoiceLockTeachingFeedback.TOO_NOISY -> R.string.teach_too_noisy
        teaching.feedback == VoiceLockTeachingFeedback.ANOTHER_VOICE -> R.string.teach_another_voice
        teaching.feedback == VoiceLockTeachingFeedback.SILENCE -> R.string.teach_silence
        teaching.feedback == VoiceLockTeachingFeedback.MICROPHONE_MISSING -> R.string.teach_mic_missing
        teaching.feedback == VoiceLockTeachingFeedback.NOT_SAVED -> R.string.failure_no_space
        speakerFailure != null && !speakerDownloading && !dictation.voiceLockModelReady -> Wording.modelFailure(speakerFailure)
        else -> null
    }

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = pageEdge())
            .verticalScroll(rememberScrollState()),
    ) {
        PageBar(
            onBack = {
                dictation.resetVoiceLockTeachingUI()
                onBack()
            },
            edge = 0.dp,
            trailing = {
                QuietButton(
                    text = stringResource(R.string.teach_skip),
                    onClick = {
                        dictation.resetVoiceLockTeachingUI()
                        onSkip()
                    },
                    modifier = Modifier.lettersEndAtEdge(),
                )
            },
        ) {
            if (stepLabel != null) {
                Text(
                    text = stepLabel,
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.grey,
                )
            }
        }

        Spacer(Modifier.height(12.dp))

        WholeWords(
            text = stringResource(R.string.teach_title),
            style = Bauspiel.Typography.title.textStyle(),
            color = palette.ink,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = stringResource(R.string.teach_body),
            style = Bauspiel.Typography.body.balancedStyle(),
            color = palette.grey,
            textAlign = TextAlign.Center,
        )

        Spacer(Modifier.height(20.dp))
        Spacer(Modifier.weight(1f))

        // Progress ring + Start / counter / Voice Lock is on.
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(144.dp),
        ) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val stroke = Stroke(width = 7.dp.toPx(), cap = StrokeCap.Round)
                drawArc(
                    color = palette.soft2,
                    startAngle = -90f,
                    sweepAngle = 360f,
                    useCenter = false,
                    style = stroke,
                )
                drawArc(
                    color = if (isCompleted) palette.ink else palette.live,
                    startAngle = -90f,
                    sweepAngle = 360f * animatedProgress,
                    useCenter = false,
                    style = stroke,
                )
            }

            when {
                isCompleted -> {
                    Text(
                        text = stringResource(R.string.teach_done),
                        style = Bauspiel.Typography.label.textStyle(),
                        color = palette.ink,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(horizontal = 16.dp).semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }
                isListening -> {
                    val secs = teaching.enrolledSeconds.toInt().coerceIn(0, 12)
                    FittingText(
                        text = stringResource(R.string.teach_counter, secs),
                        style = Bauspiel.Typography.label.textStyle(),
                        color = palette.ink,
                        modifier = Modifier.padding(horizontal = 16.dp),
                    )
                }
                !dictation.voiceLockModelReady && onDownloadSpeakerModel != null -> {
                    if (speakerDownloading) {
                        Text(
                            text = stringResource(R.string.settings_voice_lock_getting_ready),
                            style = Bauspiel.Typography.note.balancedStyle(),
                            color = palette.grey,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.padding(horizontal = 16.dp),
                        )
                    } else {
                        InkButton(
                            text = stringResource(R.string.action_download),
                            onClick = onDownloadSpeakerModel,
                            // A long word in large letters is wider than the ring.
                            modifier = Modifier.wrapContentWidth(unbounded = true),
                        )
                    }
                }
                else -> {
                    InkButton(
                        text = stringResource(R.string.teach_start),
                        enabled = dictation.voiceLockModelReady,
                        modifier = Modifier.wrapContentWidth(unbounded = true),
                        onClick = {
                            val hasMic = ContextCompat.checkSelfPermission(
                                context,
                                Manifest.permission.RECORD_AUDIO,
                            ) == PackageManager.PERMISSION_GRANTED
                            if (hasMic) {
                                dictation.startVoiceLockTeaching()
                            } else {
                                micLauncher.launch(Manifest.permission.RECORD_AUDIO)
                            }
                        },
                    )
                }
            }
        }

        Spacer(Modifier.height(16.dp))

        Reeds(
            phase = if (isListening) ReedField.Phase.LISTENING else ReedField.Phase.RESTING,
            level = { dictation.sound.value.level },
            size = ReedField.Size.CAPSULE,
            modifier = Modifier.width(120.dp).height(32.dp),
        )

        Spacer(Modifier.height(16.dp))

        if (!isCompleted) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(Bauspiel.Radius.pane))
                    .background(palette.card)
                    .border(1.dp, palette.divider, RoundedCornerShape(Bauspiel.Radius.pane))
                    .padding(16.dp),
            ) {
                Text(
                    text = stringResource(R.string.teach_read_aloud),
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.grey,
                )
                Text(
                    text = stringResource(readAloudLines[teaching.promptIndex % readAloudLines.size]),
                    style = Bauspiel.Typography.words.balancedStyle(),
                    color = palette.ink,
                    textAlign = TextAlign.Center,
                )
            }
        }

        if (feedbackRes != null) {
            Spacer(Modifier.height(12.dp))
            Text(
                text = stringResource(feedbackRes),
                style = Bauspiel.Typography.note.balancedStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
            if (isMicDenied) {
                Spacer(Modifier.height(8.dp))
                SoftButton(
                    text = stringResource(R.string.action_allow),
                    onClick = onOpenMicSettings,
                )
            }
        }

        Spacer(Modifier.height(12.dp))

        Text(
            text = teaching.microphoneName ?: stringResource(R.string.teach_phone_mic),
            style = Bauspiel.Typography.meta.textStyle(),
            color = palette.grey,
        )

        Spacer(Modifier.height(20.dp))
        Spacer(Modifier.weight(1f))

        Text(
            text = stringResource(R.string.teach_privacy),
            style = Bauspiel.Typography.meta.balancedStyle(),
            color = palette.grey,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(bottom = if (downloadBanner != null) 8.dp else 16.dp),
        )
        if (downloadBanner != null) {
            downloadBanner()
            Spacer(Modifier.height(16.dp))
        }
    }
}
