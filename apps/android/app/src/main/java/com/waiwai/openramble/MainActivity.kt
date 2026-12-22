package com.waiwai.openramble

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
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
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import com.waiwai.openramble.model.ContinuityPackStore
import com.waiwai.openramble.model.DictionarySyncLink
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.ui.screens.RootScreen
import com.waiwai.openramble.ui.theme.BauspielTheme
import kotlinx.coroutines.flow.MutableStateFlow
import java.io.File
import java.time.LocalDate
import java.time.format.DateTimeFormatter

object IncomingIntentPolicy {
    fun shouldHandleOnCreate(savedInstanceStatePresent: Boolean): Boolean = !savedInstanceStatePresent

    fun shouldConsumeAndClear(action: String?): Boolean =
        action == Intent.ACTION_VIEW ||
            action == Intent.ACTION_SEND ||
            action == MainActivity.ACTION_START_DICTATION ||
            action == MainActivity.ACTION_OPEN_ROUTE
}

class MainActivity : ComponentActivity() {
    companion object {
        const val ACTION_START_DICTATION = "com.waiwai.openramble.action.START_DICTATION"
        const val ACTION_OPEN_ROUTE = "com.waiwai.openramble.action.OPEN_ROUTE"
        const val EXTRA_START_DICTATION = "start_dictation"
        const val EXTRA_ROUTE = "route"
        const val ROUTE_MIC = "mic"
        const val ROUTE_MODEL = "model"
        const val ROUTE_HISTORY = "history"

        fun startDictationIntent(context: Context): Intent =
            Intent(context, MainActivity::class.java)
                .setAction(ACTION_START_DICTATION)
                .putExtra(EXTRA_START_DICTATION, true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)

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
            container.dictation.startRecording(forIme = false)
        } else if (!micGranted) {
            pendingRecordAfterPermission = false
            container.dictation.showMicrophoneDenied()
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

    private val vaultFolderPicker = registerForActivityResult(
        ActivityResultContracts.OpenDocumentTree(),
    ) { uri ->
        if (uri != null) {
            runCatching {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
            }
            container.settings.setVaultTreeUri(uri.toString())
            container.settings.setVaultAutoDropEnabled(true)
            container.dictation.showMessage(getString(R.string.notice_folder_connected))
        }
    }

    private val continuityPackPicker = registerForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            runCatching {
                val raw = contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                    ?: error("Empty continuity pack")
                val bundle = ContinuityPackStore.verifyAndParse(raw)
                val merged = ContinuityPackStore.mergeInto(bundle, container.takeStore, container.wordBook)
                container.dictation.showMessage(
                    getString(R.string.notice_pack_imported, merged.addedTakes, merged.addedWords),
                )
            }.onFailure {
                container.dictation.showMessage(getString(R.string.notice_pack_not_imported))
            }
        }
    }

    /** The activity draws in the language the person chose, on every Android version. */
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLanguage.localized(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(false)
        }
        applyScreenshotPolicy(container.settings.state.value.blockScreenshots)

        setContent {
            val settingsState by container.settings.state.collectAsState()
            val route by pendingRoute.collectAsState()
            LaunchedEffect(settingsState.blockScreenshots) {
                applyScreenshotPolicy(settingsState.blockScreenshots)
            }
            val dark = when (settingsState.appearance) {
                Appearance.SYSTEM -> isSystemInDarkTheme()
                Appearance.LIGHT -> false
                Appearance.DARK -> true
            }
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
                    onPickVaultFolder = {
                        vaultFolderPicker.launch(null)
                    },
                    onExportContinuityPack = ::exportContinuityPack,
                    onImportContinuityPack = {
                        continuityPackPicker.launch(arrayOf("*/*"))
                    },
                    onOpenMicSettings = ::openAppSettings,
                    onChooseLanguage = { tag -> AppLanguage.choose(this, tag) },
                )
            }
        }

        if (IncomingIntentPolicy.shouldHandleOnCreate(savedInstanceState != null)) {
            handleIncomingIntent(intent)
        }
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
            dictation.startRecording(forIme = false)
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

    private fun exportContinuityPack() {
        runCatching {
            val packJson = ContinuityPackStore.exportPack(
                takes = container.takeStore.takes.value,
                wordBook = container.wordBook,
                sourceDeviceLabel = Build.MODEL,
            )
            val stamp = LocalDate.now().format(DateTimeFormatter.BASIC_ISO_DATE)
            val exportsDir = File(cacheDir, "exports").apply { mkdirs() }
            val file = File(exportsDir, "openramble-$stamp.${ContinuityPackStore.EXTENSION}")
            file.writeText(packJson)
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val share = Intent(Intent.ACTION_SEND).apply {
                type = "application/octet-stream"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(share, getString(R.string.pack_export)))
        }.onFailure {
            container.dictation.showMessage(getString(R.string.notice_pack_not_exported))
        }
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
                if (intent.getBooleanExtra(EXTRA_START_DICTATION, false) && container.modelSetup.isReady) {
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
                val uri = intent.data ?: return
                val raw = uri.toString()
                when {
                    DictionarySyncLink.isDictionaryUrl(raw) -> {
                        pendingRoute.value = ROUTE_HISTORY
                        runCatching {
                            val result = container.wordBook.mergeSyncLink(raw)
                            container.dictation.showMessage(Wording.dictionarySummary(resources, result))
                        }.onFailure { err ->
                            container.dictation.showMessage(
                                Wording.dictionaryProblem(resources, err, R.string.dictionary_link_unreadable),
                            )
                        }
                    }
                    intent.type?.startsWith("audio/") == true || intent.type?.startsWith("video/") == true -> {
                        pendingRoute.value = ROUTE_HISTORY
                        container.importAudioUri(uri)
                    }
                }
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
