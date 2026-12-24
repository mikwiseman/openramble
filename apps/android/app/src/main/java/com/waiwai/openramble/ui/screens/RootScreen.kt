package com.waiwai.openramble.ui.screens

import androidx.activity.compose.BackHandler
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.AppContainer
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.FirstRun
import com.waiwai.openramble.model.FirstRunStep
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.model.Shortcut
import com.waiwai.openramble.system.NetworkAccess
import com.waiwai.openramble.ui.components.NoticeCapsule
import com.waiwai.openramble.ui.components.OnShortcut
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PAGE_WIDTH
import com.waiwai.openramble.ui.components.rememberGlassAccessibility
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

sealed interface Screen {
    data object Home : Screen
    data class TakeDetail(val takeId: String) : Screen
    data object Settings : Screen
    data object Words : Screen
    data object Devices : Screen
    data class Guide(val returnToSettings: Boolean = false) : Screen
    data object Licenses : Screen
    /** The first run, replayed from Settings. */
    data object Walkthrough : Screen
    data object Language : Screen
    data class VoiceLockTeaching(val returnToSettings: Boolean) : Screen
    data object WalkMode : Screen
    data object Stats : Screen
}

/**
 * The page to be on once a recording has begun. The tile, the widget and a key begin one from any page, and
 * a person has to see that the microphone is open. The voice keyboard shows its own recording.
 */
internal fun Screen.onceRecording(ui: DictationUiState): Screen = when {
    !ui.isRecording || ui.fromKeyboard -> this
    this == Screen.WalkMode || this == Screen.Walkthrough -> this
    else -> Screen.Home
}

/**
 * Keeps the open page across the redraw a change of language causes, so the
 * person stays on the list they chose from and sees it in the new language.
 */
private val ScreenSaver = Saver<Screen, String>(
    save = { screen ->
        when (screen) {
            Screen.Home -> "home"
            is Screen.TakeDetail -> "take:${screen.takeId}"
            Screen.Settings -> "settings"
            Screen.Words -> "words"
            Screen.Devices -> "devices"
            is Screen.Guide -> "guide:${screen.returnToSettings}"
            Screen.Licenses -> "licenses"
            Screen.Walkthrough -> "walkthrough"
            Screen.Language -> "language"
            is Screen.VoiceLockTeaching -> "teach:${screen.returnToSettings}"
            Screen.WalkMode -> "walk"
            Screen.Stats -> "stats"
        }
    },
    restore = { saved ->
        when {
            saved.startsWith("take:") -> Screen.TakeDetail(saved.removePrefix("take:"))
            saved.startsWith("teach:") -> Screen.VoiceLockTeaching(returnToSettings = saved.removePrefix("teach:") == "true")
            saved == "settings" -> Screen.Settings
            saved == "words" -> Screen.Words
            saved == "devices" -> Screen.Devices
            saved.startsWith("guide:") -> Screen.Guide(returnToSettings = saved.removePrefix("guide:") == "true")
            saved == "guide" -> Screen.Guide(returnToSettings = false)
            saved == "licenses" -> Screen.Licenses
            saved == "walkthrough" -> Screen.Walkthrough
            saved == "language" -> Screen.Language
            saved == "walk" -> Screen.WalkMode
            saved == "stats" -> Screen.Stats
            else -> Screen.Home
        }
    },
)

@Composable
fun RootScreen(
    container: AppContainer,
    pendingRoute: String?,
    onConsumeRoute: () -> Unit,
    onRequestRecordToggle: () -> Unit,
    onRequestContinueTake: (String) -> Unit = {},
    onRequestMicPermission: () -> Unit,
    onPickAudioFile: () -> Unit,
    onOpenAppSettings: () -> Unit,
    networkAccess: NetworkAccess,
    onAskForNetwork: () -> Unit,
    onChooseLanguage: (String) -> Unit,
) {
    val speakerDownloading by container.modelSetup.speakerDownloading.collectAsState()
    val modelPhase by container.modelSetup.phase.collectAsState()
    val activeManifest by container.modelSetup.activeManifest.collectAsState()
    val settingsState by container.settings.state.collectAsState()
    val takes by container.takeStore.takes.collectAsState()
    val ui by container.dictation.ui.collectAsState()
    val palette = BauspielPaletteCurrent

    // An empty page for a moment, rather than an empty list or the first run of someone who had it long ago.
    if (!container.takeStore.ready.collectAsState().value) {
        Box(Modifier.fillMaxSize().background(palette.sheet))
        return
    }

    var screen by rememberSaveable(stateSaver = ScreenSaver) { mutableStateOf<Screen>(Screen.Home) }
    var setupGuideOpen by rememberSaveable { mutableStateOf(false) }
    var requestedFirstRunStep by remember { mutableStateOf<FirstRunStep?>(null) }
    var asksForSearch by remember { mutableStateOf(false) }
    val modelMegabytes = DownloadPace.megabytes(activeManifest.totalBytes + container.modelSetup.speakerByteCount)

    val modelReady = modelPhase is ModelPhase.Ready
    val savedFirstRunStep = FirstRunStep.parse(settingsState.firstRunStep)

    // Decided once per session, and persisted across relaunches via firstRunStep so a
    // trial dictation never silently ends first run.
    var firstRun by rememberSaveable {
        mutableStateOf(FirstRun.isDue(settingsState.onboardingCompleted, takes.isNotEmpty(), savedFirstRunStep))
    }

    LaunchedEffect(pendingRoute, firstRun, modelReady) {
        when (pendingRoute) {
            MainActivity.ROUTE_HISTORY -> {
                if (!firstRun) screen = Screen.Home
                onConsumeRoute()
            }
            MainActivity.ROUTE_MIC -> {
                if (firstRun) {
                    requestedFirstRunStep = FirstRunStep.YOUR_VOICE
                } else {
                    onRequestMicPermission()
                }
                onConsumeRoute()
            }
            MainActivity.ROUTE_MODEL -> {
                if (firstRun) {
                    requestedFirstRunStep = FirstRunStep.TRY_IT
                } else {
                    setupGuideOpen = false
                    if (modelPhase is ModelPhase.Absent || modelPhase is ModelPhase.Failed) {
                        container.modelSetup.download()
                    }
                }
                onConsumeRoute()
            }
        }
    }

    LaunchedEffect(ui.isRecording) {
        if (!ui.isRecording || ui.fromKeyboard) return@LaunchedEffect
        // Of the first run and its replay only the last page shows a recording.
        if (firstRun || screen == Screen.Walkthrough) requestedFirstRunStep = FirstRunStep.TRY_IT
        screen = screen.onceRecording(ui)
        // The sheet lies over the record button. One whose words are kept nowhere else stays.
        if (ui.pendingVoiceNoteTakeId?.let(container.takeStore::isTemporary) == false) container.dictation.dismissVoiceNoteSheet()
    }

    // From every page, as on a computer: Ctrl+N begins a recording and never ends one, Ctrl+F searches History.
    OnShortcut { asked ->
        when {
            firstRun || !modelReady || screen == Screen.Walkthrough -> false
            asked == Shortcut.RECORD -> {
                val now = container.dictation.ui.value
                if (now.paused) container.dictation.resumeRecording() else if (!now.isRecording) onRequestRecordToggle()
                screen = screen.onceRecording(now)
                true
            }
            asked == Shortcut.SEARCH && takes.isNotEmpty() && !ui.isRecording -> {
                screen = Screen.Home
                asksForSearch = true
                true
            }
            else -> false
        }
    }

    Box(modifier = Modifier.fillMaxSize()) {
        // Under a sheet the page can be seen, but TalkBack does not wander into it.
        Box(if (ui.pendingVoiceNoteTakeId == null) Modifier else Modifier.clearAndSetSemantics {}) { when {
            firstRun -> {
                OnboardingScreen(
                    container = container,
                    isReplay = false,
                    initialStep = savedFirstRunStep,
                    requestedStep = requestedFirstRunStep,
                    onConsumeRequestedStep = { requestedFirstRunStep = null },
                    onStepChanged = { step -> container.settings.setFirstRunStep(step.name) },
                    onRequestRecordToggle = onRequestRecordToggle,
                    onOpenAppSettings = onOpenAppSettings,
                    onFinish = {
                        container.settings.setFirstRunStep(null)
                        container.settings.setOnboardingCompleted(true)
                        firstRun = false
                        screen = Screen.Home
                    },
                )
            }
            modelPhase is ModelPhase.Checking -> {
                // Avoid flashing "Checking the model" on cold start while reading the marker.
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(palette.sheet),
                )
            }
            !modelReady -> {
                if (setupGuideOpen) {
                    BackHandler { setupGuideOpen = false }
                    GuideScreen(modelMegabytes, onClose = { setupGuideOpen = false })
                } else {
                    SetupScreen(
                        setup = container.modelSetup,
                        onOpenGuide = { setupGuideOpen = true },
                    )
                }
            }
            else -> {
                // The page draws back a little with the finger, and comes forward again when the person changes their mind.
                val leaving = remember { Animatable(0f) }
                val still = rememberGlassAccessibility().reduceMotion
                val scope = rememberCoroutineScope()
                PredictiveBackHandler(enabled = screen != Screen.Home) { progress ->
                    try {
                        progress.collect { if (!still) leaving.snapTo(it.progress) }
                        screen = when (val cur = screen) {
                            Screen.Words, Screen.Devices, Screen.Licenses, Screen.Language -> Screen.Settings
                            Screen.Walkthrough -> Screen.Settings
                            is Screen.VoiceLockTeaching -> if (cur.returnToSettings) Screen.Settings else Screen.Home
                            is Screen.Guide -> if (cur.returnToSettings) Screen.Settings else Screen.Home
                            else -> Screen.Home
                        }
                        leaving.snapTo(0f)
                    } catch (_: CancellationException) {
                        scope.launch { leaving.animateTo(0f, tween(Bauspiel.Motion.Ms.move)) }
                    }
                }

                Page(
                    fillsScreen = screen is Screen.Home || screen is Screen.WalkMode || screen is Screen.Walkthrough || screen is Screen.VoiceLockTeaching,
                    leaving = leaving::value,
                ) {
                    when (val current = screen) {
                        Screen.Walkthrough -> OnboardingScreen(
                            container = container,
                            isReplay = true,
                            requestedStep = requestedFirstRunStep,
                            onConsumeRequestedStep = { requestedFirstRunStep = null },
                            onRequestRecordToggle = onRequestRecordToggle,
                            onOpenAppSettings = onOpenAppSettings,
                            onFinish = { screen = Screen.Settings },
                        )
                        Screen.Home -> HomeScreen(
                            dictation = container.dictation,
                            onToggleRecord = onRequestRecordToggle,
                            onOpenTake = { id -> screen = Screen.TakeDetail(id) },
                            onOpenAudioFile = onPickAudioFile,
                            onOpenSettings = { screen = Screen.Settings },
                            onOpenVoiceLockTeaching = {
                                screen = Screen.VoiceLockTeaching(returnToSettings = false)
                            },
                            onOpenWalkMode = {
                                // Only this tap starts the recording: the page itself can come back on its own.
                                if (!container.dictation.ui.value.isRecording) onRequestRecordToggle()
                                screen = Screen.WalkMode
                            },
                            totalWords = container.numbers.collectAsState().value.totalWords,
                            onOpenStats = { screen = Screen.Stats },
                            asksForSearch = asksForSearch,
                            onSearchOpened = { asksForSearch = false },
                        )
                        is Screen.TakeDetail -> TakeScreen(
                            takeId = current.takeId,
                            dictation = container.dictation,
                            onContinueTake = { id ->
                                onRequestContinueTake(id)
                                screen = Screen.Home
                            },
                            onBack = { screen = Screen.Home },
                        )
                        Screen.WalkMode -> WalkModeScreen(
                            dictation = container.dictation,
                            onRequestStartRecording = onRequestRecordToggle,
                            onExit = { screen = Screen.Home },
                        )
                        Screen.Stats -> {
                            val stats by container.numbers.collectAsState()
                            NumbersScreen(stats, onBack = { screen = Screen.Home })
                        }
                        Screen.Settings -> SettingsScreen(
                            settings = container.settings,
                            modelSetup = container.modelSetup,
                            dictation = container.dictation,
                            onOpenWords = { screen = Screen.Words },
                            deviceCount = container.devices.view.collectAsState().value.devices.size,
                            onOpenDevices = { screen = Screen.Devices },
                            onOpenLanguage = { screen = Screen.Language },
                            onOpenGuide = { screen = Screen.Guide(returnToSettings = true) },
                            onOpenVoiceLockTeaching = { screen = Screen.VoiceLockTeaching(returnToSettings = true) },
                            onReplayWalkthrough = { screen = Screen.Walkthrough },
                            onOpenLicenses = { screen = Screen.Licenses },
                            onBack = { screen = Screen.Home },
                        )
                        is Screen.VoiceLockTeaching -> VoiceLockTeachingScreen(
                            dictation = container.dictation,
                            speakerDownloading = speakerDownloading,
                            speakerFailure = container.modelSetup.speakerFailure.collectAsState().value,
                            onDownloadSpeakerModel = { container.modelSetup.downloadSpeakerModel() },
                            onOpenMicSettings = onOpenAppSettings,
                            onBack = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                            onSkip = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                            onCompleted = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                        )
                        Screen.Devices -> {
                            val view by container.devices.view.collectAsState()
                            DevicesScreen(
                                view = view,
                                access = networkAccess,
                                tell = container.devices::tell,
                                onAskForNetwork = onAskForNetwork,
                                onOpenAppSettings = onOpenAppSettings,
                                onBack = { screen = Screen.Settings },
                            )
                        }
                        Screen.Words -> WordsScreen(
                            wordBook = container.wordBook,
                            onBack = { screen = Screen.Settings },
                        )
                        is Screen.Guide -> GuideScreen(
                            modelMegabytes = modelMegabytes,
                            onClose = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                        )
                        Screen.Licenses -> LicensesScreen(
                            onClose = { screen = Screen.Settings },
                        )
                        Screen.Language -> LanguageScreen(
                            onChoose = onChooseLanguage,
                            onBack = { screen = Screen.Settings },
                        )
                    }
                }
            }
        }

        }

        // #19 Inline Voice-Note Reader sheet for ACTION_SEND shared audio messages.
        ui.pendingVoiceNoteTakeId?.let { voiceNoteId ->
            VoiceNoteSheet(
                takeId = voiceNoteId,
                dictation = container.dictation,
                onOpenFullTake = { id ->
                    container.dictation.dismissVoiceNoteSheet(keepInHistory = true)
                    screen = Screen.TakeDetail(id)
                },
                onDismiss = { keep ->
                    container.dictation.dismissVoiceNoteSheet(keepInHistory = keep)
                },
            )
        }

        // Root-level notice capsule so import feedback, microphone warnings, and
        // Undo appear regardless of which screen is open.
        ui.notice?.let { notice ->
            val (action, actionLabel) = when (notice) {
                Notice.MicrophoneDenied -> onOpenAppSettings to stringResource(R.string.action_allow)
                Notice.DiscardUndo -> ({ container.dictation.undoDiscard() }) to stringResource(R.string.ime_undo)
                Notice.DeleteUndo -> ({ container.dictation.undoDelete() }) to stringResource(R.string.ime_undo)
                else -> null to null
            }
            Box(
                contentAlignment = Alignment.BottomCenter,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    // Above the record button of the first page, or the row of buttons of a dictation.
                    .padding(bottom = if (modelReady && !firstRun && screen == Screen.Home) 140.dp else 96.dp, start = 16.dp, end = 16.dp),
            ) {
                NoticeCapsule(
                    notice = notice,
                    onDismiss = { container.dictation.clearNotice() },
                    onAction = action,
                    actionLabel = actionLabel,
                )
            }
        }
    }
}

/** A page of text stands in the middle of a wide screen, as wide as a line reads well. */
@Composable
private fun Page(fillsScreen: Boolean, leaving: () -> Float, content: @Composable () -> Unit) = Box(
    contentAlignment = Alignment.TopCenter,
    modifier = Modifier.fillMaxSize().background(BauspielPaletteCurrent.sheet).graphicsLayer {
        val scale = 1f - 0.06f * leaving()
        scaleX = scale
        scaleY = scale
        alpha = 1f - 0.3f * leaving()
    }.then(
        // A phone on its side has its buttons or its camera there.
        if (fillsScreen) Modifier else Modifier.windowInsetsPadding(
            WindowInsets.systemBars.union(WindowInsets.displayCutout).only(WindowInsetsSides.Horizontal),
        ),
    ),
) {
    Box(if (fillsScreen) Modifier else Modifier.widthIn(max = PAGE_WIDTH + PAGE_EDGE * 2)) { content() }
}
