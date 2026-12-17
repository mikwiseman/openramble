package com.waiwai.openramble

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import com.waiwai.openramble.model.DictionarySyncLink
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.ui.screens.RootScreen
import com.waiwai.openramble.ui.theme.BauspielTheme

object IncomingIntentPolicy {
    fun shouldHandleOnCreate(savedInstanceStatePresent: Boolean): Boolean = !savedInstanceStatePresent

    fun shouldConsumeAndClear(action: String?): Boolean =
        action == Intent.ACTION_VIEW || action == Intent.ACTION_SEND
}

class MainActivity : ComponentActivity() {
    private val container: AppContainer
        get() = (application as OpenRambleApp).container

    private var pendingRecordAfterPermission = false

    private val micPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val micGranted = granted || hasMicPermission()
        if (micGranted && pendingRecordAfterPermission) {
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
            container.dictation.importAudioUri(uri)
        }
    }

    /** The activity draws in the language the person chose, on every Android version. */
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLanguage.localized(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        setContent {
            BauspielTheme {
                RootScreen(
                    container = container,
                    onRequestRecordToggle = ::toggleRecording,
                    onPickAudioFile = {
                        audioFilePicker.launch(arrayOf("audio/*", "video/*"))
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
            Intent.ACTION_VIEW -> {
                val uri = intent.data ?: return
                val raw = uri.toString()
                when {
                    uri.scheme.equals("openramble", ignoreCase = true) &&
                        uri.host.equals("dictate", ignoreCase = true) -> {
                        if (container.modelSetup.isReady) {
                            toggleRecording()
                        }
                    }
                    DictionarySyncLink.isDictionaryUrl(raw) -> {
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
                        container.dictation.importAudioUri(uri)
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
                    container.dictation.importAudioUri(streamUri)
                }
            }
        }
        if (IncomingIntentPolicy.shouldConsumeAndClear(intent.action)) {
            setIntent(Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN))
        }
    }
}
