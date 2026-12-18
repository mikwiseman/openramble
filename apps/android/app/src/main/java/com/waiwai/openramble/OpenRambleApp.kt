package com.waiwai.openramble

import android.app.Application
import android.content.ComponentCallbacks2
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.ModelManifest
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.AppLanguage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import java.io.File

class AppContainer(app: Application) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val settings = AppSettings(app)
    val engine = SpeechEngine()
    val takeStore = TakeStore(File(app.filesDir, "takes"))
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

    val speakerManifest: ModelManifest = app.assets.open("speaker-model-manifest.json").bufferedReader().use {
        ModelManifest.parse(it.readText())
    }

    val modelSetup: ModelSetup

    init {
        dictation = DictationController(
            context = app,
            scope = scope,
            store = takeStore,
            wordBook = wordBook,
            settings = settings,
            engine = engine,
        )
        modelSetup = ModelSetup(
            manifest = manifest,
            modelsRoot = File(app.filesDir, "models"),
            scope = scope,
            onReadyChanged = { file -> dictation.onModelReady(file) },
            speakerManifest = speakerManifest,
        )
        modelSetup.refresh()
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
