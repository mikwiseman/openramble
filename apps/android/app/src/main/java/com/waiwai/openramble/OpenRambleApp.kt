package com.waiwai.openramble

import android.app.Application
import android.content.ComponentCallbacks2
import android.net.Uri
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.GhostModeController
import com.waiwai.openramble.model.ModelManifest
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.AppLanguage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.io.File

class AppContainer(app: Application) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val settings = AppSettings(app)
    val engine = SpeechEngine()
    val takeStore = TakeStore(File(app.filesDir, "takes"))
    val statsStore = RambleStatsStore(File(app.filesDir, "stats/ramble-stats.json"))
    val ghostMode = GhostModeController(settings.state.value.ghostMode, settings::setGhostMode)
    lateinit var dictation: DictationController
        private set

    val wordBook: WordBook = WordBook(File(app.filesDir, "words/words.json")) { _, _ ->
        if (::dictation.isInitialized) {
            dictation.syncVocabulary()
        }
    }

    val manifest: ModelManifest = app.assets.open("model-manifest.json").bufferedReader().use {
        ModelManifest.parse(it.readText())
    }

    val previousManifests: List<ModelManifest> = runCatching {
        app.assets.open("previous-model-manifest.json").bufferedReader().use {
            ModelManifest.parseList(it.readText())
        }
    }.getOrDefault(emptyList())

    val speakerManifest: ModelManifest = app.assets.open("speaker-model-manifest.json").bufferedReader().use {
        ModelManifest.parse(it.readText())
    }

    val modelSetup: ModelSetup
    private val startup: Job

    init {
        dictation = DictationController(
            context = app,
            scope = scope,
            store = takeStore,
            wordBook = wordBook,
            settings = settings,
            engine = engine,
            statsStore = statsStore,
            ghostMode = ghostMode,
        )
        modelSetup = ModelSetup(
            manifest = manifest,
            modelsRoot = File(app.filesDir, "models"),
            scope = scope,
            onReadyChanged = { file -> dictation.onModelReady(file) },
            speakerManifest = speakerManifest,
            previousManifests = previousManifests,
        )
        startup = scope.launch { modelSetup.refresh() }
    }

    fun importAudioUri(uri: Uri) {
        // A share can start this process. Wait for the existing model to open
        // without waiting for a new download or holding an Activity reference.
        scope.launch {
            startup.join()
            dictation.importAudioUri(uri)
        }
    }

    fun importVoiceNoteUri(uri: Uri) {
        scope.launch {
            startup.join()
            dictation.importVoiceNoteUri(uri)
        }
    }
}

class OpenRambleApp : Application() {
    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        AppLanguage.handOverToSystem(this)
        container = AppContainer(this)
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN && ::container.isInitialized) {
            container.dictation.onTrimMemory()
        }
    }
}
