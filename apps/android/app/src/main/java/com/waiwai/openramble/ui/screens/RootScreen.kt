package com.waiwai.openramble.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.waiwai.openramble.AppContainer
import com.waiwai.openramble.model.ModelPhase

sealed interface Screen {
    data object Home : Screen
    data class TakeDetail(val takeId: String) : Screen
    data object Settings : Screen
    data object Words : Screen
    data object Guide : Screen
    data object Licenses : Screen
    data object Walkthrough : Screen
}

@Composable
fun RootScreen(
    container: AppContainer,
    onRequestRecordToggle: () -> Unit,
    onPickAudioFile: () -> Unit,
    onOpenMicSettings: () -> Unit,
) {
    val modelPhase by container.modelSetup.phase.collectAsState()
    val settingsState by container.settings.state.collectAsState()
    val takes by container.takeStore.takes.collectAsState()

    var screen by remember { mutableStateOf<Screen>(Screen.Home) }
    var setupGuideOpen by remember { mutableStateOf(false) }

    val modelReady = modelPhase is ModelPhase.Ready

    // Show onboarding once on a fresh install once the model becomes ready.
    LaunchedEffect(modelReady) {
        if (modelReady && !settingsState.onboardingCompleted && takes.isEmpty()) {
            screen = Screen.Walkthrough
        }
    }

    if (!modelReady) {
        if (setupGuideOpen) {
            BackHandler { setupGuideOpen = false }
            GuideScreen(onClose = { setupGuideOpen = false })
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
            Screen.Words, Screen.Licenses -> Screen.Settings
            Screen.Walkthrough -> {
                container.settings.setOnboardingCompleted(true)
                Screen.Home
            }
            else -> Screen.Home
        }
    }

    when (val current = screen) {
        Screen.Walkthrough -> OnboardingScreen(
            onFinish = {
                container.settings.setOnboardingCompleted(true)
                screen = Screen.Home
            },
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
            onClose = { screen = Screen.Home },
        )
        Screen.Licenses -> LicensesScreen(
            onClose = { screen = Screen.Settings },
        )
    }
}
