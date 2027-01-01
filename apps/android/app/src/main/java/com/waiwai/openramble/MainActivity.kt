package com.waiwai.openramble

import android.Manifest
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.KeyEvent
import android.view.KeyboardShortcutGroup
import android.view.KeyboardShortcutInfo
import android.view.Menu
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import com.waiwai.openramble.model.Appearance
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.toArgb
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import com.waiwai.openramble.model.DeviceEvent
import com.waiwai.openramble.model.Shortcut
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.system.LocalNetwork
import com.waiwai.openramble.system.NetworkAccess
import com.waiwai.openramble.ui.screens.RootScreen
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielTheme
import kotlinx.coroutines.flow.MutableStateFlow

object IncomingIntentPolicy {
    /** Opened again from the recent apps, the activity gets its old intent, which was answered long ago. */
    fun shouldHandleOnCreate(savedInstanceStatePresent: Boolean, flags: Int = 0): Boolean =
        !savedInstanceStatePresent && flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0

    fun shouldConsumeAndClear(action: String?): Boolean =
        action == Intent.ACTION_VIEW ||
            action == Intent.ACTION_SEND ||
            action == MainActivity.ACTION_START_DICTATION ||
            action == MainActivity.ACTION_STOP_DICTATION ||
            action == MainActivity.ACTION_OPEN_ROUTE

    /**
     * The tile and the widget ask for what was drawn on them. The recording may have begun or ended by
     * itself since, and a tap may come twice: then the press only opens the app.
     */
    fun togglesRecording(action: String?, isRecording: Boolean, modelReady: Boolean): Boolean = when (action) {
        MainActivity.ACTION_START_DICTATION -> !isRecording && modelReady
        MainActivity.ACTION_STOP_DICTATION -> isRecording
        else -> false
    }
}

class MainActivity : ComponentActivity() {
    companion object {
        const val ACTION_START_DICTATION = "com.waiwai.openramble.action.START_DICTATION"
        const val ACTION_STOP_DICTATION = "com.waiwai.openramble.action.STOP_DICTATION"
        const val ACTION_OPEN_ROUTE = "com.waiwai.openramble.action.OPEN_ROUTE"
        const val EXTRA_ROUTE = "route"
        const val ROUTE_MIC = "mic"
        const val ROUTE_MODEL = "model"
        const val ROUTE_HISTORY = "history"
        private const val STATE_PENDING_RECORD = "pending_record_after_permission"
        private const val STATE_PENDING_CONTINUE = "pending_continue_take_id"
        private const val STATE_PENDING_START = "pending_start_dictation"

        fun startDictationIntent(context: Context): Intent =
            Intent(context, MainActivity::class.java)
                .setAction(ACTION_START_DICTATION)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)

        fun stopDictationIntent(context: Context): Intent =
            startDictationIntent(context).setAction(ACTION_STOP_DICTATION)

        fun routeIntent(context: Context, route: String): Intent =
            Intent(context, MainActivity::class.java)
                .setAction(ACTION_OPEN_ROUTE)
                .putExtra(EXTRA_ROUTE, route)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }

    private val container: AppContainer
        get() = (application as OpenRambleApp).container

    private var pendingRecordAfterPermission = false
    private var pendingContinueTakeId: String? = null
    private var pendingStartDictation = false
    private val pendingRoute = MutableStateFlow<String?>(null)

    private val micPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val micGranted = granted || hasMicPermission()
        val continueId = pendingContinueTakeId
        pendingContinueTakeId = null
        if (micGranted && continueId != null) {
            pendingRecordAfterPermission = false
            container.dictation.startContinuation(continueId)
        } else if (micGranted && pendingRecordAfterPermission) {
            pendingRecordAfterPermission = false
            container.dictation.startRecording()
        } else if (!micGranted) {
            pendingRecordAfterPermission = false
            container.dictation.showMicrophoneDenied()
        }
    }

    private val networkAccess = MutableStateFlow(NetworkAccess.ALLOWED)

    private val networkPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        networkAccess.value = if (granted) NetworkAccess.ALLOWED else NetworkAccess.DENIED
        if (granted) {
            // What could not be opened without it is opened now.
            for (event in listOf(DeviceEvent.Stop, DeviceEvent.Start, DeviceEvent.Adding(true))) container.devices.tell(event)
        }
    }

    private val audioFilePicker = registerForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            container.importAudioUri(uri)
            pendingRoute.value = ROUTE_HISTORY
        }
    }

    /** The activity draws in the language the person chose, on every Android version. */
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLanguage.localized(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) {
            pendingRecordAfterPermission = savedInstanceState.getBoolean(STATE_PENDING_RECORD, false)
            pendingContinueTakeId = savedInstanceState.getString(STATE_PENDING_CONTINUE)
            pendingStartDictation = savedInstanceState.getBoolean(STATE_PENDING_START, false)
        }
        enableEdgeToEdge()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(false)
        }
        applyScreenshotPolicy(container.settings.state.value.blockScreenshots)
        // The first frame already has the colour the person chose, not the one of the phone.
        val phoneIsDark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        val startsDark = isDark(container.settings.state.value.appearance, phoneIsDark)
        window.setBackgroundDrawable(ColorDrawable((if (startsDark) Bauspiel.DarkPalette else Bauspiel.LightPalette).page.toArgb()))

        setContent {
            val settingsState by container.settings.state.collectAsState()
            val route by pendingRoute.collectAsState()
            LaunchedEffect(settingsState.blockScreenshots) {
                applyScreenshotPolicy(settingsState.blockScreenshots)
            }
            // Until the system forgets the last choice, it would say that choice is the colour of the phone.
            LaunchedEffect(settingsState.appearance) {
                if (settingsState.appearance == Appearance.SYSTEM) tellSystemAppearance()
            }
            val dark = isDark(settingsState.appearance, isSystemInDarkTheme())
            LaunchedEffect(dark) {
                WindowCompat.getInsetsController(window, window.decorView).apply {
                    isAppearanceLightStatusBars = !dark
                    isAppearanceLightNavigationBars = !dark
                }
            }
            BauspielTheme(darkTheme = dark) {
                RootScreen(
                    container = container,
                    pendingRoute = route,
                    onConsumeRoute = { pendingRoute.value = null },
                    onRequestRecordToggle = ::toggleRecording,
                    onRequestContinueTake = ::startContinuingTake,
                    onRequestMicPermission = ::requestMicPermissionFromRoute,
                    onPickAudioFile = {
                        audioFilePicker.launch(arrayOf("audio/*", "video/*"))
                    },
                    onOpenAppSettings = ::openAppSettings,
                    networkAccess = networkAccess.collectAsState().value,
                    onAskForNetwork = { networkPermissionLauncher.launch(LocalNetwork.PERMISSION) },
                    onChooseLanguage = { tag -> AppLanguage.choose(this, tag) },
                )
            }
        }

        if (IncomingIntentPolicy.shouldHandleOnCreate(savedInstanceState != null, intent?.flags ?: 0)) {
            handleIncomingIntent(intent)
        }
    }

    /** The other devices are looked for only while the app is on the screen. A waiting download tries again. */
    override fun onStart() {
        super.onStart()
        container.dictation.isOnScreen = true
        if (pendingStartDictation) {
            pendingStartDictation = false
            val isRecording = container.dictation.ui.value.isRecording
            if (IncomingIntentPolicy.togglesRecording(ACTION_START_DICTATION, isRecording, container.modelSetup.isReady)) {
                toggleRecording()
            }
        }
        networkAccess.value = LocalNetwork.access(LocalNetwork.isAllowed(this), networkAccess.value)
        container.devices.tell(DeviceEvent.Start)
        container.modelSetup.stopWaiting()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_PENDING_RECORD, pendingRecordAfterPermission)
        outState.putString(STATE_PENDING_CONTINUE, pendingContinueTakeId)
        outState.putBoolean(STATE_PENDING_START, pendingStartDictation)
    }

    override fun onStop() {
        if (!isChangingConfigurations) container.dictation.isOnScreen = false
        container.devices.tell(DeviceEvent.Stop)
        // The system draws the first picture of the next start by itself, so it has to know the choice.
        // Said while nobody looks: the page is laid out anew after a change.
        tellSystemAppearance()
        super.onStop()
    }

    private fun tellSystemAppearance() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            getSystemService(UiModeManager::class.java)?.setApplicationNightMode(
                when (container.settings.state.value.appearance) {
                    Appearance.SYSTEM -> UiModeManager.MODE_NIGHT_AUTO
                    Appearance.LIGHT -> UiModeManager.MODE_NIGHT_NO
                    Appearance.DARK -> UiModeManager.MODE_NIGHT_YES
                },
            )
        }
    }

    override fun onDestroy() {
        if (isFinishing) container.dictation.onClosed()
        super.onDestroy()
    }

    private fun isDark(appearance: Appearance, system: Boolean): Boolean = when (appearance) {
        Appearance.SYSTEM -> system
        Appearance.LIGHT -> false
        Appearance.DARK -> true
    }

    private fun applyScreenshotPolicy(block: Boolean) {
        if (block) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    private fun requestMicPermissionFromRoute() {
        if (hasMicPermission()) return
        pendingRecordAfterPermission = false
        micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    /** The system's own list of shortcuts, which Meta+/ opens. */
    override fun onProvideKeyboardShortcuts(data: MutableList<KeyboardShortcutGroup>, menu: Menu?, deviceId: Int) {
        super.onProvideKeyboardShortcuts(data, menu, deviceId)
        data += KeyboardShortcutGroup(
            getString(R.string.app_name),
            Shortcut.entries.map {
                KeyboardShortcutInfo(getString(it.label), it.keyCode, if (it.withCtrl) KeyEvent.META_CTRL_ON else 0)
            },
        )
    }

    private fun hasMicPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun toggleRecording() {
        val dictation = container.dictation
        if (dictation.ui.value.isRecording) {
            dictation.stopAndTranscribe()
            return
        }
        if (hasMicPermission()) {
            dictation.startRecording()
            return
        }
        // Only the microphone: notifications are asked at their own moment,
        // in the first run, where it says why.
        pendingRecordAfterPermission = true
        micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
    }

    private fun startContinuingTake(takeId: String) {
        if (hasMicPermission()) {
            container.dictation.startContinuation(takeId)
            return
        }
        pendingContinueTakeId = takeId
        micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
    }

    private fun openAppSettings() {
        val intent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", packageName, null),
        )
        runCatching { startActivity(intent) }
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        when (intent.action) {
            ACTION_START_DICTATION -> {
                if (lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
                    val isRecording = container.dictation.ui.value.isRecording
                    if (IncomingIntentPolicy.togglesRecording(intent.action, isRecording, container.modelSetup.isReady)) {
                        toggleRecording()
                    }
                } else {
                    pendingStartDictation = true
                }
            }
            ACTION_STOP_DICTATION -> {
                pendingStartDictation = false
                val isRecording = container.dictation.ui.value.isRecording
                if (IncomingIntentPolicy.togglesRecording(intent.action, isRecording, container.modelSetup.isReady)) {
                    toggleRecording()
                }
            }
            ACTION_OPEN_ROUTE -> {
                val route = intent.getStringExtra(EXTRA_ROUTE)
                if (route != null) {
                    pendingRoute.value = route
                }
            }
            Intent.ACTION_VIEW -> {
                // The manifest lets only audio and video through, and many apps do not repeat the kind here.
                val uri = intent.data ?: return
                pendingRoute.value = ROUTE_HISTORY
                container.importAudioUri(uri)
            }
            Intent.ACTION_SEND -> {
                val streamUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                if (streamUri != null) {
                    container.importVoiceNoteUri(streamUri)
                }
            }
        }
        if (IncomingIntentPolicy.shouldConsumeAndClear(intent.action)) {
            setIntent(Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN))
        }
    }
}
