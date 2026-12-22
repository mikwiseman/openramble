package com.waiwai.openramble.ui.screens

import androidx.activity.compose.BackHandler
import androidx.activity.compose.PredictiveBackHandler
import kotlinx.coroutines.CancellationException
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.AppContainer
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.FirstRun
import com.waiwai.openramble.model.FirstRunStep
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.ui.components.BauspielStatsCard
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.NoticeCapsule
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle

sealed interface Screen {
    data object Home : Screen
    data class TakeDetail(val takeId: String, val initialSeekSec: Double? = null) : Screen
    data object Settings : Screen
    data object Words : Screen
    data class Guide(val returnToSettings: Boolean = false) : Screen
    data object Licenses : Screen
    /** The first run, replayed from Settings. */
    data object Walkthrough : Screen
    data object Language : Screen
    data class VoiceLockTeaching(val fresh: Boolean, val returnToSettings: Boolean) : Screen
    data object WalkMode : Screen
    data class Stats(val returnToSettings: Boolean = false) : Screen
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
            is Screen.Guide -> "guide:${screen.returnToSettings}"
            Screen.Licenses -> "licenses"
            Screen.Walkthrough -> "walkthrough"
            Screen.Language -> "language"
            is Screen.VoiceLockTeaching -> "teach:${screen.fresh}:${screen.returnToSettings}"
            Screen.WalkMode -> "walk"
            is Screen.Stats -> "stats:${screen.returnToSettings}"
        }
    },
    restore = { saved ->
        when {
            saved.startsWith("take:") -> Screen.TakeDetail(saved.removePrefix("take:"))
            saved.startsWith("teach:") -> {
                val parts = saved.split(":")
                Screen.VoiceLockTeaching(
                    fresh = parts.getOrNull(1) == "true",
                    returnToSettings = parts.getOrNull(2) == "true",
                )
            }
            saved == "settings" -> Screen.Settings
            saved == "words" -> Screen.Words
            saved.startsWith("guide:") -> Screen.Guide(returnToSettings = saved.removePrefix("guide:") == "true")
            saved == "guide" -> Screen.Guide(returnToSettings = false)
            saved == "licenses" -> Screen.Licenses
            saved == "walkthrough" -> Screen.Walkthrough
            saved == "language" -> Screen.Language
            saved == "walk" -> Screen.WalkMode
            saved.startsWith("stats:") -> Screen.Stats(returnToSettings = saved.removePrefix("stats:") == "true")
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
    onPickVaultFolder: () -> Unit = {},
    onExportContinuityPack: () -> Unit = {},
    onImportContinuityPack: () -> Unit = {},
    onOpenMicSettings: () -> Unit,
    onChooseLanguage: (String) -> Unit,
) {
    val speakerDownloading by container.modelSetup.speakerDownloading.collectAsState()
    val modelPhase by container.modelSetup.phase.collectAsState()
    val activeManifest by container.modelSetup.activeManifest.collectAsState()
    val settingsState by container.settings.state.collectAsState()
    val takes by container.takeStore.takes.collectAsState()
    val ui by container.dictation.ui.collectAsState()
    val palette = BauspielPaletteCurrent

    var screen by rememberSaveable(stateSaver = ScreenSaver) { mutableStateOf<Screen>(Screen.Home) }
    var activeTab by rememberSaveable { mutableStateOf(HomeTab.DICTATE) }
    var setupGuideOpen by rememberSaveable { mutableStateOf(false) }
    var requestedFirstRunStep by remember { mutableStateOf<FirstRunStep?>(null) }
    val modelName = activeManifest.displayName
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
                if (!firstRun) {
                    screen = Screen.Home
                    activeTab = HomeTab.HISTORY
                }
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

    Box(modifier = Modifier.fillMaxSize()) {
        when {
            firstRun -> {
                OnboardingScreen(
                    container = container,
                    isReplay = false,
                    initialStep = savedFirstRunStep,
                    requestedStep = requestedFirstRunStep,
                    onConsumeRequestedStep = { requestedFirstRunStep = null },
                    onStepChanged = { step -> container.settings.setFirstRunStep(step.name) },
                    onRequestRecordToggle = onRequestRecordToggle,
                    onOpenAppSettings = onOpenMicSettings,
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
                        .background(palette.page),
                )
            }
            !modelReady -> {
                if (setupGuideOpen) {
                    BackHandler { setupGuideOpen = false }
                    GuideScreen(modelName, modelMegabytes, onClose = { setupGuideOpen = false })
                } else {
                    SetupScreen(
                        setup = container.modelSetup,
                        onOpenGuide = { setupGuideOpen = true },
                    )
                }
            }
            else -> {
                PredictiveBackHandler(enabled = screen != Screen.Home) { progress ->
                    try {
                        progress.collect { }
                        screen = when (val cur = screen) {
                            Screen.Words, Screen.Licenses, Screen.Language -> Screen.Settings
                            Screen.Walkthrough -> Screen.Settings
                            is Screen.VoiceLockTeaching -> if (cur.returnToSettings) Screen.Settings else Screen.Home
                            is Screen.Guide -> if (cur.returnToSettings) Screen.Settings else Screen.Home
                            is Screen.Stats -> if (cur.returnToSettings) Screen.Settings else Screen.Home
                            Screen.WalkMode -> Screen.Home
                            else -> Screen.Home
                        }
                    } catch (_: CancellationException) {
                        // Gesture cancelled; stay on the current screen.
                    }
                }

                when (val current = screen) {
                    Screen.Walkthrough -> OnboardingScreen(
                        container = container,
                        isReplay = true,
                        onRequestRecordToggle = onRequestRecordToggle,
                        onOpenAppSettings = onOpenMicSettings,
                        onFinish = { screen = Screen.Settings },
                    )
                    Screen.Home -> HomeScreen(
                        dictation = container.dictation,
                        activeTab = activeTab,
                        onSelectTab = { activeTab = it },
                        onToggleRecord = onRequestRecordToggle,
                        onOpenTake = { id -> screen = Screen.TakeDetail(id) },
                        onOpenTakeAt = { id, seekSec -> screen = Screen.TakeDetail(id, initialSeekSec = seekSec) },
                        onOpenAudioFile = onPickAudioFile,
                        onOpenGuide = { screen = Screen.Guide(returnToSettings = false) },
                        onOpenSettings = { screen = Screen.Settings },
                        onOpenVoiceLockTeaching = {
                            screen = Screen.VoiceLockTeaching(fresh = false, returnToSettings = false)
                        },
                        onOpenMicPermission = onOpenMicSettings,
                        onOpenWalkMode = {
                            // Only this tap starts the recording: the page itself can come back on its own.
                            if (!container.dictation.ui.value.isRecording) onRequestRecordToggle()
                            screen = Screen.WalkMode
                        },
                        onOpenStats = { screen = Screen.Stats(returnToSettings = false) },
                    )
                    is Screen.TakeDetail -> TakeScreen(
                        takeId = current.takeId,
                        dictation = container.dictation,
                        initialSeekSec = current.initialSeekSec,
                        onContinueTake = { id ->
                            onRequestContinueTake(id)
                            activeTab = HomeTab.DICTATE
                            screen = Screen.Home
                        },
                        onBack = { screen = Screen.Home },
                    )
                    Screen.WalkMode -> WalkModeScreen(
                        dictation = container.dictation,
                        onRequestStartRecording = onRequestRecordToggle,
                        onExit = { screen = Screen.Home },
                    )
                    is Screen.Stats -> {
                        val rambleStats by container.statsStore.stats.collectAsState()
                        Column(
                            modifier = Modifier
                                .fillMaxSize()
                                .background(palette.page)
                                .statusBarsPadding()
                                .navigationBarsPadding(),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                            ) {
                                IconBlock(
                                    iconRes = R.drawable.bs_il_back,
                                    contentDesc = stringResource(R.string.action_back),
                                    onClick = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                                )
                                Text(
                                    text = "Ramble Stats",
                                    style = Bauspiel.Typography.title.textStyle(),
                                    color = palette.ink,
                                    modifier = Modifier.padding(start = 12.dp),
                                )
                            }
                            Column(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .verticalScroll(rememberScrollState())
                                    .padding(horizontal = 20.dp, vertical = 12.dp),
                            ) {
                                BauspielStatsCard(stats = rambleStats)
                                Spacer(Modifier.height(24.dp))
                            }
                        }
                    }
                    Screen.Settings -> SettingsScreen(
                        settings = container.settings,
                        modelSetup = container.modelSetup,
                        dictation = container.dictation,
                        onOpenWords = { screen = Screen.Words },
                        onOpenLanguage = { screen = Screen.Language },
                        onOpenGuide = { screen = Screen.Guide(returnToSettings = true) },
                        onOpenVoiceLockTeaching = { fresh ->
                            screen = Screen.VoiceLockTeaching(fresh = fresh, returnToSettings = true)
                        },
                        onReplayWalkthrough = { screen = Screen.Walkthrough },
                        onOpenLicenses = { screen = Screen.Licenses },
                        onOpenStats = { screen = Screen.Stats(returnToSettings = true) },
                        onPickVaultFolder = onPickVaultFolder,
                        onExportContinuityPack = onExportContinuityPack,
                        onImportContinuityPack = onImportContinuityPack,
                        onBack = { screen = Screen.Home },
                    )
                    is Screen.VoiceLockTeaching -> VoiceLockTeachingScreen(
                        dictation = container.dictation,
                        fresh = current.fresh,
                        speakerDownloading = speakerDownloading,
                        onDownloadSpeakerModel = { container.modelSetup.downloadSpeakerModel() },
                        onOpenMicSettings = onOpenMicSettings,
                        onBack = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                        onSkip = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                        onCompleted = { screen = if (current.returnToSettings) Screen.Settings else Screen.Home },
                    )
                    Screen.Words -> WordsScreen(
                        wordBook = container.wordBook,
                        onBack = { screen = Screen.Settings },
                    )
                    is Screen.Guide -> GuideScreen(
                        modelName = modelName,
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
        // discard Undo appear regardless of which screen is open.
        ui.notice?.let { notice ->
            val (action, actionLabel) = when (notice) {
                Notice.MicrophoneDenied -> onOpenMicSettings to stringResource(R.string.action_allow)
                Notice.DiscardUndo -> ({ container.dictation.undoDiscard() }) to stringResource(R.string.ime_undo)
                else -> null to null
            }
            Box(
                contentAlignment = Alignment.BottomCenter,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(bottom = 96.dp, start = 16.dp, end = 16.dp),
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
