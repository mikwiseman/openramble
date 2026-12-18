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
    val speakerManifest: ModelManifest? = null,
    private val onSpeakerReadyChanged: suspend (Boolean) -> Unit = {},
) {
    private val _phase = MutableStateFlow<ModelPhase>(initialPhase())
    val phase: StateFlow<ModelPhase> = _phase.asStateFlow()

    private val _speakerReady = MutableStateFlow(
        speakerManifest?.let { isMarkerPresent(it) } ?: false,
    )
    val speakerReady: StateFlow<Boolean> = _speakerReady.asStateFlow()

    private fun isMarkerPresent(m: ModelManifest): Boolean {
        val file = m.modelFile(modelsRoot)
        val marker = m.readyMarker(modelsRoot)
        return file.exists() && file.length() == m.primaryFile.byteCount && marker.exists()
    }

    private fun initialPhase(): ModelPhase =
        if (isMarkerPresent(manifest)) ModelPhase.Ready(manifest.modelFile(modelsRoot)) else ModelPhase.Checking

    private val _speakerDownloading = MutableStateFlow(false)
    val speakerDownloading: StateFlow<Boolean> = _speakerDownloading.asStateFlow()

    val modelName: String get() = manifest.displayName
    val speakerByteCount: Long get() = speakerManifest?.totalBytes ?: 0L
    val byteCount: Long get() = manifest.totalBytes + speakerByteCount

    val isReady: Boolean
        get() = _phase.value is ModelPhase.Ready

    val isSpeakerReady: Boolean
        get() = _speakerReady.value

    val readyFile: File?
        get() = (_phase.value as? ModelPhase.Ready)?.modelFile

    private var activeJob: Job? = null
    private var speakerJob: Job? = null

    private suspend fun isManifestInstalled(m: ModelManifest): Boolean = withContext(Dispatchers.IO) {
        val file = m.modelFile(modelsRoot)
        val marker = m.readyMarker(modelsRoot)
        val expectedBytes = m.primaryFile.byteCount
        if (file.exists() && file.length() == expectedBytes && marker.exists()) {
            return@withContext true
        }
        val validUnmarked = file.exists() && file.length() == expectedBytes &&
            ModelDownload.verifySha256(file, m.primaryFile.sha256)
        if (validUnmarked) {
            marker.parentFile?.mkdirs()
            marker.writeText("""{"modelID":"${m.modelID}","revision":"${m.revision}"}""")
            return@withContext true
        }
        false
    }

    /** Returns after the engine has opened the file, even with a ready marker on disk. */
    suspend fun refresh() {
        if (activeJob?.isActive == true) return
        if (_phase.value !is ModelPhase.Ready) {
            _phase.value = ModelPhase.Checking
        }
        val speakerInstalled = speakerManifest?.let { isManifestInstalled(it) } ?: false
        _speakerReady.value = speakerInstalled
        onSpeakerReadyChanged(speakerInstalled)

        val file = manifest.modelFile(modelsRoot)
        if (isManifestInstalled(manifest)) {
            _phase.value = ModelPhase.Ready(file)
            onReadyChanged(file)
        } else {
            _phase.value = ModelPhase.Absent
            onReadyChanged(null)
        }
    }

    fun download() {
        if (activeJob?.isActive == true) return
        activeJob = scope.launch {
            val speaker = speakerManifest
            val needsSpeaker = speaker != null && !isManifestInstalled(speaker)
            val speakerBytes = if (needsSpeaker) speaker.totalBytes else 0L
            val total = manifest.totalBytes + speakerBytes
            _phase.value = ModelPhase.Downloading(0L, total)
            try {
                // Download the small speaker weights first so Voice Lock can
                // start teaching while the larger speech model downloads.
                if (needsSpeaker) {
                    _speakerDownloading.value = true
                    try {
                        ModelDownload.downloadAndVerify(
                            manifest = speaker,
                            modelsRoot = modelsRoot,
                            onProgress = { received, _ ->
                                _phase.value = ModelPhase.Downloading(received, total)
                            },
                            onVerifying = {
                                _phase.value = ModelPhase.Downloading(speakerBytes, total)
                            },
                        )
                        _speakerReady.value = true
                        onSpeakerReadyChanged(true)
                    } finally {
                        _speakerDownloading.value = false
                    }
                }
                val installed = ModelDownload.downloadAndVerify(
                    manifest = manifest,
                    modelsRoot = modelsRoot,
                    onProgress = { received, _ ->
                        _phase.value = ModelPhase.Downloading(speakerBytes + received, total)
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

    fun downloadSpeakerModel() {
        val speaker = speakerManifest ?: return
        if (speakerJob?.isActive == true || activeJob?.isActive == true) return
        speakerJob = scope.launch {
            _speakerDownloading.value = true
            try {
                ModelDownload.downloadAndVerify(
                    manifest = speaker,
                    modelsRoot = modelsRoot,
                    onProgress = { _, _ -> },
                    onVerifying = {},
                )
                _speakerReady.value = true
                onSpeakerReadyChanged(true)
            } catch (_: Throwable) {
                _speakerReady.value = isManifestInstalled(speaker)
            } finally {
                _speakerDownloading.value = false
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
        speakerJob?.cancel()
        speakerJob = null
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
