package com.waiwai.openramble.model

import com.waiwai.openramble.system.ModelDamagedException
import com.waiwai.openramble.system.ModelDownload
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** Why the speech model is not there after a download, as a kind the app words in its own language. */
enum class ModelFailure {
    DOWNLOAD_STOPPED,
    DAMAGED,
}

sealed interface ModelPhase {
    data object Checking : ModelPhase
    data object Absent : ModelPhase
    data class Downloading(val received: Long, val total: Long) : ModelPhase
    data object Verifying : ModelPhase
    data class Ready(val modelFile: File) : ModelPhase
    data class Failed(val reason: ModelFailure) : ModelPhase
    data object Removing : ModelPhase
}

class ModelSetup(
    val manifest: ModelManifest,
    private val modelsRoot: File,
    private val scope: CoroutineScope,
    private val onReadyChanged: suspend (File?) -> Unit,
) {
    private val _phase = MutableStateFlow<ModelPhase>(ModelPhase.Checking)
    val phase: StateFlow<ModelPhase> = _phase.asStateFlow()

    val modelName: String get() = manifest.displayName
    val byteCount: Long get() = manifest.totalBytes

    val isReady: Boolean
        get() = _phase.value is ModelPhase.Ready

    val readyFile: File?
        get() = (_phase.value as? ModelPhase.Ready)?.modelFile

    private var activeJob: Job? = null

    fun refresh() {
        if (activeJob?.isActive == true) return
        scope.launch {
            _phase.value = ModelPhase.Checking
            val file = manifest.modelFile(modelsRoot)
            val marker = manifest.readyMarker(modelsRoot)
            val expectedBytes = manifest.primaryFile.byteCount
            val installed = withContext(Dispatchers.IO) {
                file.exists() && file.length() == expectedBytes && marker.exists()
            }
            if (installed) {
                _phase.value = ModelPhase.Ready(file)
                onReadyChanged(file)
                return@launch
            }
            // Adopt an already-present valid model file (e.g. restored or pushed locally).
            val validUnmarked = withContext(Dispatchers.IO) {
                file.exists() && file.length() == expectedBytes &&
                    ModelDownload.verifySha256(file, manifest.primaryFile.sha256)
            }
            if (validUnmarked) {
                withContext(Dispatchers.IO) {
                    marker.parentFile?.mkdirs()
                    marker.writeText("""{"modelID":"${manifest.modelID}","revision":"${manifest.revision}"}""")
                }
                _phase.value = ModelPhase.Ready(file)
                onReadyChanged(file)
            } else {
                _phase.value = ModelPhase.Absent
                onReadyChanged(null)
            }
        }
    }

    fun download() {
        if (activeJob?.isActive == true) return
        activeJob = scope.launch {
            _phase.value = ModelPhase.Downloading(0L, manifest.totalBytes)
            try {
                val installed = ModelDownload.downloadAndVerify(
                    manifest = manifest,
                    modelsRoot = modelsRoot,
                    onProgress = { received, total ->
                        _phase.value = ModelPhase.Downloading(received, total)
                    },
                    onVerifying = {
                        _phase.value = ModelPhase.Verifying
                    },
                )
                _phase.value = ModelPhase.Ready(installed)
                onReadyChanged(installed)
            } catch (_: CancellationException) {
                _phase.value = ModelPhase.Absent
            } catch (t: Throwable) {
                _phase.value = ModelPhase.Failed(
                    if (t is ModelDamagedException) ModelFailure.DAMAGED else ModelFailure.DOWNLOAD_STOPPED,
                )
            }
        }
    }

    fun cancelDownload() {
        activeJob?.cancel()
        activeJob = null
        _phase.value = ModelPhase.Absent
    }

    fun removeModel() {
        activeJob?.cancel()
        activeJob = null
        scope.launch {
            _phase.value = ModelPhase.Removing
            onReadyChanged(null)
            withContext(Dispatchers.IO) {
                File(modelsRoot, manifest.modelID).deleteRecursively()
                manifest.stagingDir(modelsRoot).deleteRecursively()
            }
            _phase.value = ModelPhase.Absent
        }
    }
}
