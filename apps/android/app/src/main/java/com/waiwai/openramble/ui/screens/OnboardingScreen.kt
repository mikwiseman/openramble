package com.waiwai.openramble.ui.screens

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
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
import com.waiwai.openramble.model.FirstRunConditions
import com.waiwai.openramble.model.FirstRunDemo
import com.waiwai.openramble.model.FirstRunGate
import com.waiwai.openramble.model.FirstRunStep
import com.waiwai.openramble.model.KeyboardAction
import com.waiwai.openramble.model.KeyboardState
import com.waiwai.openramble.model.MicrophoneQuestion
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.SetupAction
import com.waiwai.openramble.model.SetupTask
import com.waiwai.openramble.model.TourTopic
import com.waiwai.openramble.model.Trial
import com.waiwai.openramble.model.TrialState
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.CircleActionButton
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.NoticeCapsule
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.RecordBlock
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SkylineView
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.isolated
import com.waiwai.openramble.ui.components.labelCase
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.Locale

/**
 * The first run, and its replay from Settings. Six screens, one idea each,
 * with one ink button at the bottom that is either the thing to do or dead
 * with the reason under it. The rules live in [FirstRunGate]; this file only
 * draws them and carries out what the buttons ask.
 */
@Composable
fun OnboardingScreen(
    container: AppContainer,
    isReplay: Boolean,
    onRequestRecordToggle: () -> Unit,
    onOpenAppSettings: () -> Unit,
    onFinish: () -> Unit,
) {
    val context = LocalContext.current
    val palette = BauspielPaletteCurrent
    val modelPhase by container.modelSetup.phase.collectAsState()
    val ui by container.dictation.ui.collectAsState()
    val takes by container.takeStore.takes.collectAsState()

    val notificationsNeeded = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
    var micGranted by remember { mutableStateOf(context.granted(Manifest.permission.RECORD_AUDIO)) }
    var notificationsGranted by remember { mutableStateOf(notificationsNeeded && context.granted(Manifest.permission.POST_NOTIFICATIONS)) }
    var keyboard by remember { mutableStateOf(readKeyboard(context)) }

    var step by rememberSaveable {
        mutableStateOf(if (isReplay) FirstRunStep.WELCOME else FirstRunStep.first(micGranted))
    }
    var micRefused by rememberSaveable { mutableStateOf(false) }
    var notificationsAnswered by rememberSaveable { mutableStateOf(false) }
    var trialStartMs by rememberSaveable { mutableLongStateOf(0L) }
    var trialSucceeded by rememberSaveable { mutableStateOf(false) }
    var trialSkipped by rememberSaveable { mutableStateOf(false) }
    var keyboardSkipped by rememberSaveable { mutableStateOf(false) }
    var guideOpen by rememberSaveable { mutableStateOf(false) }
    var wasAway by remember { mutableStateOf(false) }
    var returned by remember { mutableStateOf(false) }

    val micLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        micGranted = granted || context.granted(Manifest.permission.RECORD_AUDIO)
        micRefused = !micGranted
    }
    val notificationsLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        notificationsGranted = granted
        notificationsAnswered = true
    }

    // Settings, the keyboard list and the keyboard picker all change things
    // behind the app's back: read them again whenever the person returns.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        micGranted = context.granted(Manifest.permission.RECORD_AUDIO)
        if (micGranted) micRefused = false
        notificationsGranted = notificationsNeeded && context.granted(Manifest.permission.POST_NOTIFICATIONS)
        keyboard = readKeyboard(context)
        if (wasAway) returned = true
        wasAway = false
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { wasAway = true }
    // The dropped download can surface a moment after the return: one retry per return.
    LaunchedEffect(returned, modelPhase) {
        if (returned && FirstRun.resumesDownloadOnReturn(step, modelPhase)) {
            returned = false
            container.modelSetup.download()
        }
    }
    DisposableEffect(Unit) {
        val resolver = context.contentResolver
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                keyboard = readKeyboard(context)
            }
        }
        for (name in listOf(Settings.Secure.DEFAULT_INPUT_METHOD, Settings.Secure.ENABLED_INPUT_METHODS)) {
            runCatching { resolver.registerContentObserver(Settings.Secure.getUriFor(name), false, observer) }
        }
        onDispose { resolver.unregisterContentObserver(observer) }
    }

    // The try-out's take is the first one made after it opened.
    LaunchedEffect(step) {
        if (step == FirstRunStep.TRY_IT && trialStartMs == 0L) trialStartMs = System.currentTimeMillis()
    }
    val since = if (trialStartMs == 0L) Long.MAX_VALUE else trialStartMs
    val trial = Trial.of(
        isRecording = ui.isRecording,
        takes = takes,
        before = takes.filter { it.createdAtMs < since }.map { it.id }.toSet(),
    )
    LaunchedEffect(trial.succeeded) {
        if (trial.succeeded) trialSucceeded = true
    }

    val conditions = FirstRunConditions(
        microphoneGranted = micGranted,
        notificationsNeeded = notificationsNeeded,
        notificationsSettled = notificationsGranted || notificationsAnswered,
        model = modelPhase,
        isDictationBusy = ui.isRecording || ui.isTranscribing,
        trialDone = trialSucceeded || trialSkipped,
        keyboard = keyboard,
        keyboardSkipped = keyboardSkipped,
        isReplay = isReplay,
    )

    // Setup moves on by itself when its last task lands under their eyes.
    val setupComplete = SetupTask.current(conditions) == null
    val setupCompleteOnEntry = remember(step) { setupComplete }
    LaunchedEffect(step, setupComplete) {
        if (FirstRunGate.leavesSetupByItself(step, setupCompleteOnEntry, setupComplete, isReplay)) {
            delay(1_100L)
            step = FirstRunStep.TRY_IT
        }
    }

    KeepScreenOn(modelPhase is ModelPhase.Downloading || modelPhase is ModelPhase.Verifying)

    val goBack: () -> Unit = {
        val previous = step.previous
        if (previous != null) step = previous else onFinish()
    }
    BackHandler(enabled = isReplay || step != FirstRunStep.WELCOME) {
        if (!conditions.isDictationBusy) goBack()
    }

    val languageTag = remember { AppLanguage.current(context) }
    val animate = remember { animationsOn(context) }
    val megabytes = DownloadPace.megabytes(container.modelSetup.byteCount)

    Box(Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .background(palette.page)
                .statusBarsPadding()
                .navigationBarsPadding()
                .imePadding(),
        ) {
            AnimatedContent(
                targetState = step,
                transitionSpec = { fadeIn(tween(220)) togetherWith fadeOut(tween(120)) },
                label = "firstRunStep",
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
            ) { shown ->
                StepPage {
                    when (shown) {
                        FirstRunStep.WELCOME -> WelcomeStep(languageTag, animate)
                        FirstRunStep.SETUP -> SetupStep(conditions, micRefused, modelPhase)
                        FirstRunStep.TRY_IT -> TryItStep(
                            languageTag = languageTag,
                            trial = trial,
                            heights = ui.skylineHeights,
                            liveDraft = ui.liveDraft,
                            isRecording = ui.isRecording,
                            onToggle = onRequestRecordToggle,
                            onDiscard = { container.dictation.discardRecording() },
                        )
                        FirstRunStep.KEYBOARD -> KeyboardStep(keyboard, animate)
                        FirstRunStep.TOUR -> TourStep(languageTag, isReplay, animate, onOpenGuide = { guideOpen = true })
                        FirstRunStep.READY -> ReadyStep()
                    }
                }
            }

            ui.notice?.takeIf { step == FirstRunStep.TRY_IT }?.let { notice ->
                Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp)) {
                    NoticeCapsule(
                        notice = notice,
                        onDismiss = { container.dictation.clearNotice() },
                        onAction = onOpenAppSettings,
                        actionLabel = stringResource(R.string.action_allow),
                    )
                }
            }

            Footer(
                step = step,
                conditions = conditions,
                primaryTitle = primaryTitle(step, conditions, micRefused, megabytes),
                note = FirstRunGate.deadButtonReason(step, conditions)?.let { stringResource(it) }
                    ?: footnote(step, modelPhase)?.let { stringResource(it) },
                onBack = goBack,
                onJump = { step = it },
                onSkip = {
                    when (step) {
                        FirstRunStep.SETUP -> notificationsAnswered = true
                        FirstRunStep.TRY_IT -> {
                            trialSkipped = true
                            step = FirstRunStep.KEYBOARD
                        }
                        FirstRunStep.KEYBOARD -> {
                            keyboardSkipped = true
                            step = FirstRunStep.TOUR
                        }
                        else -> Unit
                    }
                },
                onPrimary = {
                    when (step) {
                        FirstRunStep.WELCOME -> {
                            if (step.downloadsOnContinue(modelPhase)) container.modelSetup.download()
                            step = FirstRunStep.SETUP
                        }
                        FirstRunStep.SETUP -> when (SetupAction.current(conditions, micRefused)) {
                            SetupAction.ASK_MICROPHONE -> micLauncher.launch(Manifest.permission.RECORD_AUDIO)
                            SetupAction.OPEN_MICROPHONE_SETTINGS -> onOpenAppSettings()
                            SetupAction.ASK_NOTIFICATIONS -> notificationsLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            SetupAction.DOWNLOAD, SetupAction.RETRY_DOWNLOAD -> container.modelSetup.download()
                            SetupAction.WAIT -> Unit
                            SetupAction.NEXT -> step = FirstRunStep.TRY_IT
                        }
                        FirstRunStep.TRY_IT -> step = FirstRunStep.KEYBOARD
                        FirstRunStep.KEYBOARD -> when (KeyboardAction.current(keyboard)) {
                            KeyboardAction.OPEN_SETTINGS ->
                                runCatching { context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS)) }
                            KeyboardAction.CHOOSE ->
                                context.getSystemService(InputMethodManager::class.java)?.showInputMethodPicker()
                            KeyboardAction.NEXT -> step = FirstRunStep.TOUR
                        }
                        FirstRunStep.TOUR -> step = FirstRunStep.READY
                        FirstRunStep.READY -> onFinish()
                    }
                },
            )
        }

        // The full guide opens over the tour, so closing it returns to the same topic.
        if (guideOpen) {
            BackHandler { guideOpen = false }
            GuideScreen(
                modelName = container.modelSetup.modelName,
                modelMegabytes = megabytes,
                onClose = { guideOpen = false },
            )
        }
    }
}

/** The ink button's words for this step, as the person will act on them. */
@Composable
private fun primaryTitle(step: FirstRunStep, conditions: FirstRunConditions, micRefused: Boolean, megabytes: Int): String =
    when (step) {
        FirstRunStep.WELCOME ->
            if (step.downloadsOnContinue(conditions.model)) {
                stringResource(R.string.setup_download, megabytes)
            } else {
                stringResource(R.string.first_run_get_started)
            }
        // Download is the only title with a blank; the others ignore the number.
        FirstRunStep.SETUP -> stringResource(SetupAction.current(conditions, micRefused).title, megabytes)
        FirstRunStep.KEYBOARD -> stringResource(KeyboardAction.current(conditions.keyboard).title)
        FirstRunStep.READY -> stringResource(R.string.action_done)
        FirstRunStep.TRY_IT, FirstRunStep.TOUR -> stringResource(R.string.action_continue)
    }

/** The line under a live ink button, where it has something to add. */
@StringRes
private fun footnote(step: FirstRunStep, model: ModelPhase): Int? = when {
    step.downloadsOnContinue(model) -> R.string.first_run_download_note
    step == FirstRunStep.READY -> R.string.first_run_replay_note
    else -> null
}

/** One screen's content: top-aligned under the same margin, scrolling when it does not fit. */
@Composable
private fun StepPage(content: @Composable ColumnScope.() -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val viewport = maxHeight
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState()),
        ) {
            Column(
                modifier = Modifier
                    .widthIn(max = 480.dp)
                    .fillMaxWidth()
                    .heightIn(min = viewport)
                    .padding(start = 24.dp, end = 24.dp, top = 40.dp, bottom = 16.dp),
            ) {
                content()
            }
        }
    }
}

@Composable
private fun Title(@StringRes id: Int, vararg args: Any) {
    Text(
        text = labelResource(id, *args),
        style = Bauspiel.Typography.title.textStyle(),
        color = BauspielPaletteCurrent.ink,
    )
}

@Composable
private fun Body(text: String, modifier: Modifier = Modifier) {
    Text(
        text = text,
        style = Bauspiel.Typography.body.textStyle(),
        color = BauspielPaletteCurrent.ink,
        modifier = modifier,
    )
}

@Composable
private fun Note(text: String, modifier: Modifier = Modifier) {
    Text(
        text = text,
        style = Bauspiel.Typography.note.textStyle(),
        color = BauspielPaletteCurrent.grey,
        modifier = modifier,
    )
}

// ---- Welcome ----

@Composable
private fun WelcomeStep(languageTag: String, animate: Boolean) {
    val palette = BauspielPaletteCurrent
    val example = demoExample(languageTag)
    Row(verticalAlignment = Alignment.CenterVertically) {
        AppMark(size = 36.dp)
        Spacer(Modifier.width(10.dp))
        Text(
            text = stringResource(R.string.app_name),
            style = Bauspiel.Typography.heading.textStyle(),
            color = palette.ink,
        )
    }
    Spacer(Modifier.height(28.dp))
    Text(
        text = labelResource(R.string.first_run_motto),
        style = Bauspiel.Typography.display.textStyle().copy(lineBreak = LineBreak.Heading),
        color = palette.ink,
    )
    Spacer(Modifier.height(14.dp))
    Body(stringResource(R.string.first_run_subtitle))
    Spacer(Modifier.height(32.dp))
    WelcomeDemo(spoken = example.first, typed = example.second, animate = animate)
    Spacer(Modifier.height(24.dp))
    Note(stringResource(R.string.first_run_privacy))
}

/**
 * The spoken and typed example for the app's language. Hebrew shows the
 * English example, read from the English strings, because a phone does not
 * hear Hebrew.
 */
@Composable
private fun demoExample(languageTag: String): Pair<String, String> {
    val context = LocalContext.current
    val spoken = FirstRunDemo.spoken(languageTag)
    val typed = FirstRunDemo.typed(languageTag)
    if (!FirstRunDemo.exampleInEnglish(languageTag)) {
        return stringResource(spoken) to stringResource(typed)
    }
    val english = remember(context) { englishResources(context) }
    return english.getString(spoken) to english.getString(typed)
}

@Composable
private fun demoSuggestion(languageTag: String): String {
    val context = LocalContext.current
    val id = FirstRunDemo.suggestion(languageTag)
    if (!FirstRunDemo.exampleInEnglish(languageTag)) return stringResource(id)
    return remember(context) { englishResources(context) }.getString(id)
}

private fun englishResources(context: Context) =
    context.createConfigurationContext(
        Configuration(context.resources.configuration).apply { setLocale(Locale.ENGLISH) },
    ).resources

// ---- Setup ----

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ColumnScope.SetupStep(conditions: FirstRunConditions, micRefused: Boolean, model: ModelPhase) {
    val palette = BauspielPaletteCurrent
    val current = SetupTask.current(conditions)

    // What setup needs, and how far it has come.
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier.semantics(mergeDescendants = true) {},
    ) {
        SetupTask.shown(conditions).forEach { task ->
            val done = task.isDone(conditions)
            Row(verticalAlignment = Alignment.CenterVertically) {
                // Leave room for the check so finishing a step never reflows the header.
                Box(Modifier.size(14.dp), contentAlignment = Alignment.Center) {
                    if (done) {
                        SignView(BauspielSign.DONE, size = 14.dp)
                    } else {
                        Box(
                            Modifier
                                .size(10.dp)
                                .clip(RoundedCornerShape(Bauspiel.Radius.small))
                                .background(if (task == current) palette.ink else palette.soft3),
                        )
                    }
                }
                Spacer(Modifier.width(8.dp))
                Text(
                    text = labelResource(task.title),
                    style = Bauspiel.Typography.smallLabel.textStyle(),
                    color = if (task == current) palette.ink else palette.grey,
                )
            }
        }
    }
    Spacer(Modifier.height(28.dp))

    when (current) {
        SetupTask.MICROPHONE -> if (micRefused) {
            SignView(BauspielSign.NEEDS_YOU, size = 28.dp)
            Spacer(Modifier.height(16.dp))
            Title(R.string.first_run_mic_off_title)
            Spacer(Modifier.height(12.dp))
            Body(stringResource(R.string.first_run_mic_off_body))
            Spacer(Modifier.height(12.dp))
            Note(stringResource(R.string.first_run_mic_off_where))
        } else {
            val question = MicrophoneQuestion.on(Build.VERSION.SDK_INT)
            Title(R.string.first_run_mic_title)
            Spacer(Modifier.height(12.dp))
            Body(stringResource(R.string.first_run_mic_why))
            Spacer(Modifier.height(24.dp))
            SystemQuestionPicture(
                question = stringResource(R.string.first_run_mic_question),
                answers = question.answers.map { stringResource(it) },
                chosen = question.answers.indexOf(question.choose),
                icon = R.drawable.bs_ic_microphone,
            )
            Spacer(Modifier.height(14.dp))
            Note(
                stringResource(R.string.first_run_android_asks, isolated(stringResource(question.choose))) + " " +
                    stringResource(R.string.first_run_privacy),
            )
        }
        SetupTask.NOTIFICATIONS -> {
            Title(R.string.first_run_notifications_title)
            Spacer(Modifier.height(12.dp))
            Body(stringResource(R.string.first_run_notifications_why))
            Spacer(Modifier.height(24.dp))
            SystemQuestionPicture(
                question = stringResource(R.string.first_run_notifications_question),
                answers = listOf(stringResource(R.string.first_run_android_allow), stringResource(R.string.first_run_dont_allow)),
                chosen = 0,
            )
            Spacer(Modifier.height(14.dp))
            Note(
                stringResource(R.string.first_run_android_asks, isolated(stringResource(R.string.first_run_android_allow))) + " " +
                    stringResource(R.string.first_run_notifications_privacy),
            )
        }
        SetupTask.MODEL -> {
            Title(R.string.first_run_model_title)
            Spacer(Modifier.height(12.dp))
            Body(
                stringResource(
                    if (model is ModelPhase.Absent || model is ModelPhase.Failed) {
                        R.string.first_run_model_needed
                    } else {
                        R.string.setup_note
                    },
                ),
            )
            Spacer(Modifier.height(28.dp))
            ModelProgress(model, horizontalAlignment = Alignment.Start)
        }
        null -> {
            SignView(BauspielSign.DONE, size = 28.dp)
            Spacer(Modifier.height(16.dp))
            Title(R.string.first_run_setup_done_title)
            Spacer(Modifier.height(12.dp))
            Body(stringResource(R.string.first_run_setup_done_body))
        }
    }

    // The download runs underneath the questions; a line keeps it in sight.
    if (current != SetupTask.MODEL && model is ModelPhase.Downloading) {
        Spacer(Modifier.weight(1f))
        Spacer(Modifier.height(24.dp))
        Text(
            text = stringResource(
                R.string.first_run_model_line,
                DownloadPace.megabytesReceived(model.received),
                DownloadPace.megabytes(model.total),
            ),
            style = Bauspiel.Typography.meta.textStyle(),
            color = palette.grey,
        )
    }
}

// ---- Try it ----

@Composable
private fun ColumnScope.TryItStep(
    languageTag: String,
    trial: Trial,
    heights: List<Int>,
    liveDraft: String,
    isRecording: Boolean,
    onToggle: () -> Unit,
    onDiscard: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    Title(R.string.first_run_try_title)
    Spacer(Modifier.height(12.dp))
    Body(stringResource(R.string.first_run_try_gesture))
    Spacer(Modifier.height(24.dp))

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 168.dp)
            .clip(RoundedCornerShape(Bauspiel.Radius.large))
            .background(palette.card)
            .border(1.dp, palette.divider, RoundedCornerShape(Bauspiel.Radius.large))
            .padding(20.dp),
    ) {
        when (trial.state) {
            TrialState.WAITING -> {
                PadLabel(stringResource(R.string.first_run_try_saying))
                Spacer(Modifier.height(8.dp))
                Text(
                    text = demoSuggestion(languageTag),
                    style = Bauspiel.Typography.words.contentStyle(),
                    color = palette.ink,
                )
            }
            TrialState.LISTENING -> {
                SkylineView(heights = heights)
                Spacer(Modifier.height(14.dp))
                Text(
                    text = liveDraft.ifBlank { labelResource(R.string.state_listening) },
                    style = if (liveDraft.isBlank()) Bauspiel.Typography.label.textStyle() else Bauspiel.Typography.words.contentStyle(),
                    color = palette.grey,
                    maxLines = 5,
                )
            }
            TrialState.WRITING -> {
                WritingDots(dotSize = 8.dp)
                Spacer(Modifier.height(14.dp))
                PadLabel(labelResource(R.string.state_writing))
            }
            TrialState.WRITTEN -> {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    SignView(BauspielSign.DONE, size = 20.dp)
                    Spacer(Modifier.width(10.dp))
                    PadLabel(stringResource(R.string.first_run_try_works))
                }
                Spacer(Modifier.height(10.dp))
                Text(
                    text = trial.text,
                    style = Bauspiel.Typography.words.contentStyle(),
                    color = palette.ink,
                    maxLines = 6,
                )
            }
            TrialState.NOTHING_HEARD, TrialState.NOT_WRITTEN -> {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    SignView(BauspielSign.NEEDS_YOU, size = 20.dp)
                    Spacer(Modifier.width(10.dp))
                    PadLabel(
                        stringResource(
                            if (trial.state == TrialState.NOTHING_HEARD) R.string.state_nothing_heard else R.string.state_not_written,
                        ),
                    )
                }
                Spacer(Modifier.height(10.dp))
                Text(
                    text = demoSuggestion(languageTag),
                    style = Bauspiel.Typography.words.contentStyle(),
                    color = palette.grey,
                )
            }
        }
    }
    Spacer(Modifier.height(12.dp))
    Note(stringResource(FirstRunDemo.note(languageTag)))

    Spacer(Modifier.weight(1f))
    Spacer(Modifier.height(24.dp))
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            if (isRecording) {
                CircleActionButton(
                    iconRes = R.drawable.bs_ic_close,
                    contentDesc = stringResource(R.string.action_discard),
                    diameter = 48.dp,
                    onClick = onDiscard,
                )
            }
        }
        RecordBlock(recording = isRecording, onClick = onToggle)
        Spacer(Modifier.weight(1f))
    }
}

@Composable
private fun PadLabel(text: String) {
    Text(
        text = labelCase(text),
        style = Bauspiel.Typography.smallLabel.textStyle(),
        color = BauspielPaletteCurrent.grey,
    )
}

// ---- Keyboard ----

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun KeyboardStep(keyboard: KeyboardState, animate: Boolean) {
    val typing = WindowInsets.isImeVisible
    var field by remember { mutableStateOf("") }
    when (keyboard) {
        KeyboardState.OFF -> {
            Title(R.string.first_run_keyboard_title)
            Spacer(Modifier.height(12.dp))
            Body(stringResource(R.string.first_run_keyboard_why))
            Spacer(Modifier.height(24.dp))
            KeyboardListPicture(animate)
            Spacer(Modifier.height(24.dp))
            listOf(
                R.string.first_run_keyboard_step_open,
                R.string.first_run_keyboard_step_turn_on,
                R.string.first_run_keyboard_step_warning,
                R.string.first_run_keyboard_step_back,
            ).forEachIndexed { index, line ->
                NumberedLine(index + 1, stringResource(line))
            }
        }
        KeyboardState.ENABLED, KeyboardState.CHOSEN -> {
            val chosen = keyboard == KeyboardState.CHOSEN
            if (chosen) {
                SignView(BauspielSign.DONE, size = 28.dp)
                Spacer(Modifier.height(16.dp))
            }
            Title(if (chosen) R.string.first_run_keyboard_ready_title else R.string.first_run_keyboard_pick_title)
            Spacer(Modifier.height(12.dp))
            Body(
                if (chosen) {
                    stringResource(R.string.first_run_keyboard_ready_body, isolated(labelResource(R.string.ime_abc)))
                } else {
                    stringResource(R.string.first_run_keyboard_pick_body, isolated(stringResource(R.string.settings_switch_keyboard)))
                },
            )
            if (!typing) {
                Spacer(Modifier.height(24.dp))
                if (chosen) KeyboardPicture() else KeyboardPickerPicture()
            }
            Spacer(Modifier.height(24.dp))
            FieldBlock(
                value = field,
                onValueChange = { field = it },
                placeholder = stringResource(R.string.first_run_keyboard_field),
                singleLine = false,
                maxLines = 3,
            )
        }
    }
}

@Composable
private fun NumberedLine(number: Int, text: String) {
    val palette = BauspielPaletteCurrent
    Row(modifier = Modifier.padding(vertical = 6.dp)) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(24.dp)
                .clip(RoundedCornerShape(Bauspiel.Radius.block))
                .background(palette.ink),
        ) {
            Text(
                text = number.toString(),
                style = Bauspiel.Typography.smallLabel.textStyle(),
                color = palette.onInk,
            )
        }
        Spacer(Modifier.width(14.dp))
        Body(text, Modifier.weight(1f))
    }
}

// ---- Tour ----

@Composable
private fun TourStep(languageTag: String, isReplay: Boolean, animate: Boolean, onOpenGuide: () -> Unit) {
    val palette = BauspielPaletteCurrent
    val topics = TourTopic.entries
    val pager = rememberPagerState { topics.size }
    val scope = rememberCoroutineScope()
    var touched by rememberSaveable { mutableStateOf(false) }
    val dragged by pager.interactionSource.collectIsDraggedAsState()
    LaunchedEffect(dragged) {
        if (dragged) touched = true
    }

    // Keyed on the settled page: the current page flips halfway through the
    // scroll, and restarting there would cancel the scroll and leave two
    // topics half on screen.
    LaunchedEffect(pager.settledPage, touched) {
        val next = topics[pager.settledPage].autoNext ?: return@LaunchedEffect
        if (!TourTopic.playsByItself(isReplay, touched, reduceMotion = !animate)) return@LaunchedEffect
        delay(TourTopic.AUTO_ADVANCE_MS)
        pager.animateScrollToPage(next.ordinal)
    }

    Title(R.string.first_run_tour_title)
    Spacer(Modifier.height(12.dp))
    Body(stringResource(R.string.first_run_tour_body))
    Spacer(Modifier.height(24.dp))

    // Every topic, one tap away.
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
        topics.forEachIndexed { index, topic ->
            val on = index == pager.currentPage
            val title = stringResource(topic.title(languageTag))
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .height(40.dp)
                    .clip(RoundedCornerShape(Bauspiel.Radius.block))
                    .background(if (on) palette.ink else palette.soft)
                    .clickable(role = Role.Tab) {
                        touched = true
                        scope.launch { pager.animateScrollToPage(index) }
                    }
                    .semantics { contentDescription = title },
            ) {
                Icon(
                    painter = painterResource(topicIcon(topic)),
                    contentDescription = null,
                    tint = if (on) palette.onInk else palette.ink,
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
    Spacer(Modifier.height(16.dp))

    val cleanExample = demoExample(languageTag)
    HorizontalPager(
        state = pager,
        pageSpacing = 24.dp,
        verticalAlignment = Alignment.Top,
        modifier = Modifier.fillMaxWidth(),
    ) { page ->
        val topic = topics[page]
        Column(Modifier.fillMaxWidth()) {
            TourPicture(topic, cleanExample, animate)
            Spacer(Modifier.height(20.dp))
            Text(
                text = labelResource(topic.title(languageTag)),
                style = Bauspiel.Typography.heading.textStyle(),
                color = palette.ink,
            )
            Spacer(Modifier.height(8.dp))
            Body(topicDetail(topic, languageTag))
        }
    }
    Spacer(Modifier.height(12.dp))
    QuietButton(text = stringResource(R.string.guide_title), onClick = onOpenGuide)
}

@Composable
private fun topicDetail(topic: TourTopic, languageTag: String): String = when (topic) {
    TourTopic.TILE -> stringResource(topic.detail(languageTag), isolated(stringResource(R.string.tile_label)))
    TourTopic.WIDGET -> stringResource(topic.detail(languageTag), isolated(stringResource(R.string.widget_label)))
    else -> stringResource(topic.detail(languageTag))
}

private fun topicIcon(topic: TourTopic): Int = when (topic) {
    TourTopic.CLEAN_UP -> R.drawable.bs_ic_edit_16
    TourTopic.KEYBOARD -> R.drawable.bs_ic_key_16
    TourTopic.TILE -> R.drawable.bs_ic_settings_16
    TourTopic.WIDGET -> R.drawable.bs_ic_screen_16
    TourTopic.FILES -> R.drawable.bs_ic_file_16
    TourTopic.HISTORY -> R.drawable.bs_ic_search_16
    TourTopic.WORDS -> R.drawable.bs_ic_words_16
    TourTopic.LANGUAGES -> R.drawable.bs_ic_sound_16
}

// ---- Ready ----

@Composable
private fun ReadyStep() {
    val palette = BauspielPaletteCurrent
    Title(R.string.first_run_ready_title)
    Spacer(Modifier.height(12.dp))
    Body(stringResource(R.string.first_run_ready_body))
    Spacer(Modifier.height(36.dp))
    Text(
        text = labelResource(R.string.first_run_signs),
        style = Bauspiel.Typography.smallLabel.textStyle(),
        color = palette.grey,
    )
    Spacer(Modifier.height(18.dp))
    val signs = listOf(
        Triple(BauspielSign.SKYLINE, R.string.first_run_sign_listening, R.string.first_run_sign_listening_meaning),
        Triple(BauspielSign.DOTS, R.string.state_writing, R.string.first_run_sign_writing_meaning),
        Triple(BauspielSign.DONE, R.string.action_done, R.string.first_run_sign_done_meaning),
        Triple(BauspielSign.NEEDS_YOU, R.string.first_run_sign_needs_you, R.string.first_run_sign_needs_you_meaning),
    )
    signs.chunked(2).forEach { pair ->
        Row(horizontalArrangement = Arrangement.spacedBy(20.dp), modifier = Modifier.fillMaxWidth()) {
            pair.forEach { (sign, label, meaning) ->
                SignMeaning(
                    sign = sign,
                    label = stringResource(label),
                    meaning = stringResource(meaning),
                    modifier = Modifier
                        .weight(1f)
                        .semantics(mergeDescendants = true) {},
                )
            }
        }
        Spacer(Modifier.height(24.dp))
    }
}

// ---- Footer ----

@Composable
private fun Footer(
    step: FirstRunStep,
    conditions: FirstRunConditions,
    primaryTitle: String,
    note: String?,
    onBack: () -> Unit,
    onJump: (FirstRunStep) -> Unit,
    onSkip: () -> Unit,
    onPrimary: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val busy = conditions.isDictationBusy
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 24.dp, end = 24.dp, bottom = 16.dp),
    ) {
        Box(
            modifier = Modifier
                .widthIn(max = 480.dp)
                .fillMaxWidth()
                .height(Bauspiel.Size.control),
        ) {
            if (step.previous != null) {
                QuietButton(
                    text = stringResource(R.string.action_back),
                    onClick = onBack,
                    enabled = !busy,
                    modifier = Modifier.align(Alignment.CenterStart),
                )
            }
            StepBlocks(step, conditions, onJump, Modifier.align(Alignment.Center))
            if (FirstRunGate.showsSkip(step, conditions)) {
                QuietButton(
                    text = stringResource(R.string.onboarding_skip),
                    onClick = onSkip,
                    modifier = Modifier.align(Alignment.CenterEnd),
                )
            }
        }
        Spacer(Modifier.height(12.dp))
        InkButton(
            text = primaryTitle,
            onClick = onPrimary,
            wide = true,
            enabled = FirstRunGate.deadButtonReason(step, conditions) == null,
            modifier = Modifier.widthIn(max = 480.dp),
        )
        if (note != null) {
            Spacer(Modifier.height(10.dp))
            Text(
                text = note,
                style = Bauspiel.Typography.note.textStyle(),
                color = palette.grey,
                textAlign = TextAlign.Center,
                modifier = Modifier.widthIn(max = 420.dp),
            )
        }
    }
}

/** Where the person is: one block per step, the current one long, the open ones tappable. */
@Composable
private fun StepBlocks(
    step: FirstRunStep,
    conditions: FirstRunConditions,
    onJump: (FirstRunStep) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    val description = stringResource(R.string.first_run_step, step.number, FirstRunStep.count)
    Row(
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier.semantics { contentDescription = description },
    ) {
        FirstRunStep.entries.forEach { each ->
            val open = FirstRunGate.canJump(step, each, conditions)
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(width = if (each == step) 26.dp else 14.dp, height = 32.dp)
                    .clickable(enabled = open, onClick = { onJump(each) }),
            ) {
                Box(
                    Modifier
                        .size(width = if (each == step) 20.dp else 8.dp, height = 8.dp)
                        .clip(RoundedCornerShape(Bauspiel.Radius.small))
                        .background(if (each <= step) palette.ink else palette.soft3),
                )
            }
        }
    }
}

// ---- System reads ----

private fun Context.granted(permission: String): Boolean =
    ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

/** Whether OpenRamble Voice is off, turned on, or the keyboard in use. */
private fun readKeyboard(context: Context): KeyboardState {
    val imm = context.getSystemService(InputMethodManager::class.java) ?: return KeyboardState.OFF
    val enabled = imm.enabledInputMethodList.map { it.id }
    val current = runCatching {
        Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
    }.getOrNull()
    return KeyboardState.of(enabled, current, context.packageName)
}

/** False when the person turned animations off in Android's settings. */
private fun animationsOn(context: Context): Boolean =
    Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) != 0f
