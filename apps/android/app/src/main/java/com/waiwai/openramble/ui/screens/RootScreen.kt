package com.waiwai.openramble.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import com.waiwai.openramble.AppContainer
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.FirstRun
import com.waiwai.openramble.model.ModelPhase

sealed interface Screen {
    data object Home : Screen
    data class TakeDetail(val takeId: String) : Screen
    data object Settings : Screen
    data object Words : Screen
    data object Guide : Screen
    data object Licenses : Screen
    /** The first run, replayed from Settings. */
    data object Walkthrough : Screen
    data object Language : Screen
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
            Screen.Guide -> "guide"
            Screen.Licenses -> "licenses"
            Screen.Walkthrough -> "walkthrough"
            Screen.Language -> "language"
        }
    },
    restore = { saved ->
        when {
            saved.startsWith("take:") -> Screen.TakeDetail(saved.removePrefix("take:"))
            saved == "settings" -> Screen.Settings
            saved == "words" -> Screen.Words
            saved == "guide" -> Screen.Guide
            saved == "licenses" -> Screen.Licenses
            saved == "walkthrough" -> Screen.Walkthrough
            saved == "language" -> Screen.Language
            else -> Screen.Home
        }
    },
)

@Composable
fun RootScreen(
    container: AppContainer,
    onRequestRecordToggle: () -> Unit,
    onPickAudioFile: () -> Unit,
    onOpenMicSettings: () -> Unit,
    onChooseLanguage: (String) -> Unit,
) {
    val modelPhase by container.modelSetup.phase.collectAsState()
    val settingsState by container.settings.state.collectAsState()
    val takes by container.takeStore.takes.collectAsState()

    var screen by rememberSaveable(stateSaver = ScreenSaver) { mutableStateOf<Screen>(Screen.Home) }
    var setupGuideOpen by remember { mutableStateOf(false) }
    val modelName = container.modelSetup.modelName
    val modelMegabytes = DownloadPace.megabytes(container.modelSetup.byteCount)

    val modelReady = modelPhase is ModelPhase.Ready

    // Decided once, so the take the first run itself makes, or a redraw for
    // a new language, does not end it early.
    var firstRun by rememberSaveable {
        mutableStateOf(FirstRun.isDue(settingsState.onboardingCompleted, takes.isNotEmpty()))
    }
    if (firstRun) {
        OnboardingScreen(
            container = container,
            isReplay = false,
            onRequestRecordToggle = onRequestRecordToggle,
            onOpenAppSettings = onOpenMicSettings,
            onFinish = {
                container.settings.setOnboardingCompleted(true)
                firstRun = false
                screen = Screen.Home
            },
        )
        return
    }

    if (!modelReady) {
        if (setupGuideOpen) {
            BackHandler { setupGuideOpen = false }
            GuideScreen(modelName, modelMegabytes, onClose = { setupGuideOpen = false })
        } else {
            SetupScreen(
                setup = container.modelSetup,
                onOpenGuide = { setupGuideOpen = true },
            )
        }
        return
    }

    BackHandler(enabled = screen != Screen.Home) {
        screen = when (screen) {
            Screen.Words, Screen.Licenses, Screen.Language -> Screen.Settings
            Screen.Walkthrough -> Screen.Settings
            else -> Screen.Home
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
            onToggleRecord = onRequestRecordToggle,
            onOpenTake = { id -> screen = Screen.TakeDetail(id) },
            onOpenAudioFile = onPickAudioFile,
            onOpenGuide = { screen = Screen.Guide },
            onOpenSettings = { screen = Screen.Settings },
            onOpenMicPermission = onOpenMicSettings,
        )
        is Screen.TakeDetail -> TakeScreen(
            takeId = current.takeId,
            dictation = container.dictation,
            onBack = { screen = Screen.Home },
        )
        Screen.Settings -> SettingsScreen(
            settings = container.settings,
            modelSetup = container.modelSetup,
            dictation = container.dictation,
            onOpenWords = { screen = Screen.Words },
            onOpenLanguage = { screen = Screen.Language },
            onOpenGuide = { screen = Screen.Guide },
            onReplayWalkthrough = { screen = Screen.Walkthrough },
            onOpenLicenses = { screen = Screen.Licenses },
            onBack = { screen = Screen.Home },
        )
        Screen.Words -> WordsScreen(
            wordBook = container.wordBook,
            onBack = { screen = Screen.Settings },
        )
        Screen.Guide -> GuideScreen(
            modelName = modelName,
            modelMegabytes = modelMegabytes,
            onClose = { screen = Screen.Home },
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
