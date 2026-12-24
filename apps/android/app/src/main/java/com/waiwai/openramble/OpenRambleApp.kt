package com.waiwai.openramble

import android.app.Application
import android.content.ComponentCallbacks2
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.Devices
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.ModelManifest
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.model.RambleStats
import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.system.DictationWidgetProvider
import com.waiwai.openramble.system.LocalNetwork
import com.waiwai.openramble.system.ModelDownloadJob
import com.waiwai.openramble.system.Nearby
import com.waiwai.openramble.system.SystemBonjour
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.Executors

class AppContainer(app: Application) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val settings = AppSettings(app)
    val engine = SpeechEngine()

    /** One thread for the files. The numbers and the dictionary are read first, so they are there when the list is. */
    private val disk = Executors.newSingleThreadExecutor()
    val statsStore: RambleStatsStore = RambleStatsStore(File(app.filesDir, "stats/ramble-stats.json"), disk) { devices.touched() }
    lateinit var dictation: DictationController
        private set

    val wordBook: WordBook = WordBook(File(app.filesDir, "words/words.json"), disk) { _, _ ->
        dictation.syncVocabulary()
        devices.touched()
    }
    val takeStore = TakeStore(File(app.filesDir, "takes"), disk, disk)

    /** The person's other devices, with the same dictionary and numbers. */
    val devices: Devices = Devices(
        file = File(app.filesDir, "devices/devices.json"),
        name = Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL,
        wordBook = wordBook,
        stats = statsStore,
    ) { tell ->
        check(LocalNetwork.isAllowed(app)) { "the person has not allowed it" }
        Nearby({ lines -> SystemBonjour(app, lines) }, tell)
    }

    /** What was said on all devices of this person. */
    val numbers: StateFlow<RambleStats> = combine(statsStore.stats, devices.others) { own, others -> own + others }
        .stateIn(scope, SharingStarted.Eagerly, statsStore.stats.value)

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
            microphoneThread = Dispatchers.IO.limitedParallelism(1),
        )
        modelSetup = ModelSetup(
            manifest = manifest,
            modelsRoot = File(app.filesDir, "models"),
            scope = scope,
            onReadyChanged = { file -> dictation.onModelReady(file) },
            speakerManifest = speakerManifest,
            previousManifests = previousManifests,
            keeper = ModelDownloadJob.Keeper(app),
        )
        startup = scope.launch { modelSetup.refresh() }
        dictation.opening = startup
        dictation.writeWhatWasCutOff()
        scope.launch {
            startup.join()
            dictation.followOwnNames()
        }
        // The widget asks this container what to say, so it is drawn once there is one. Without a name of its own
        // the first drawing would run right here, before the app has the container.
        scope.launch(Dispatchers.Main) {
            combine(dictation.ui, settings.state, dictation.keptVoices) { ui, chosen, voices ->
                Triple(ui.isRecording, chosen.voiceLockEnabled, voices.isKnown)
            }.distinctUntilChanged().collect { withContext(Dispatchers.Default) { DictationWidgetProvider.refresh(app) } }
        }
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
