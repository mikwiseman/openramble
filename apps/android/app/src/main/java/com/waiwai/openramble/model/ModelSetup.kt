package com.waiwai.openramble.model

import com.waiwai.openramble.system.ModelDamagedException
import com.waiwai.openramble.system.ModelDownload
import com.waiwai.openramble.system.ServerRefusedException
import com.waiwai.openramble.system.meansFullDisk
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import java.io.File
import java.io.FileInputStream

/** Why the speech model is not there after a download, as a kind the app words in its own language. */
enum class ModelFailure {
    DOWNLOAD_STOPPED,
    DAMAGED,
    NO_SPACE,
}

sealed interface ModelPhase {
    data object Checking : ModelPhase
    data object Absent : ModelPhase

    /** While it is [waiting] the network is away, and the download goes on by itself when it is back. */
    data class Downloading(val received: Long, val total: Long, val waiting: Boolean = false) : ModelPhase
    data object Verifying : ModelPhase
    data class Ready(val modelFile: File) : ModelPhase
    data class Failed(val reason: ModelFailure) : ModelPhase
    data object Removing : ModelPhase
}

/** Lets a download the person started go on when they leave the app. */
interface DownloadKeeper {
    /** A download of [bytes] begins. Whether it will be taken up again after the network was away. */
    fun begin(bytes: Long): Boolean

    /** There is nothing left to download. */
    fun end()

    /** Only while the app runs. */
    object None : DownloadKeeper {
        override fun begin(bytes: Long) = false
        override fun end() = Unit
    }
}

class ModelSetup(
    val manifest: ModelManifest,
    private val modelsRoot: File,
    private val scope: CoroutineScope,
    private val onReadyChanged: suspend (File?) -> Unit,
    val speakerManifest: ModelManifest? = null,
    private val onSpeakerReadyChanged: suspend (Boolean) -> Unit = {},
    val previousManifests: List<ModelManifest> = emptyList(),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val keeper: DownloadKeeper = DownloadKeeper.None,
    private val downloader: suspend (
        manifest: ModelManifest,
        modelsRoot: File,
        onProgress: (received: Long, total: Long) -> Unit,
        onVerifying: () -> Unit,
    ) -> File = { m, root, onProgress, onVerifying ->
        ModelDownload.downloadAndVerify(m, root, onProgress, onVerifying)
    },
) {
    private val initialInstalled: ModelManifest? = initialInstalledManifest()

    private val _activeManifest = MutableStateFlow(initialInstalled ?: manifest)
    val activeManifest: StateFlow<ModelManifest> = _activeManifest.asStateFlow()

    private val _upgradeAvailable = MutableStateFlow(
        initialInstalled != null && !sameRelease(initialInstalled, manifest),
    )
    val upgradeAvailable: StateFlow<Boolean> = _upgradeAvailable.asStateFlow()

    private val _upgradePhase = MutableStateFlow<ModelPhase>(ModelPhase.Absent)
    val upgradePhase: StateFlow<ModelPhase> = _upgradePhase.asStateFlow()

    private val _phase = MutableStateFlow<ModelPhase>(
        if (initialInstalled != null) {
            ModelPhase.Ready(initialInstalled.modelFile(modelsRoot))
        } else {
            ModelPhase.Checking
        },
    )
    val phase: StateFlow<ModelPhase> = _phase.asStateFlow()

    /** The download that is under way, of the first model or of a newer one, until its model is open. */
    val underWay: Flow<ModelPhase?> = combine(_phase, _upgradePhase) { first, newer ->
        listOf(first, newer).firstOrNull { it is ModelPhase.Downloading || it is ModelPhase.Verifying }
    }

    private val _speakerReady = MutableStateFlow(
        speakerManifest?.let { isMarkerPresent(it) } ?: false,
    )
    val speakerReady: StateFlow<Boolean> = _speakerReady.asStateFlow()

    private val _speakerDownloading = MutableStateFlow(false)
    val speakerDownloading: StateFlow<Boolean> = _speakerDownloading.asStateFlow()

    private val _speakerFailure = MutableStateFlow<ModelFailure?>(null)

    /** Why the last download of the speaker model alone ended without it. */
    val speakerFailure: StateFlow<ModelFailure?> = _speakerFailure.asStateFlow()

    val speakerByteCount: Long get() = speakerManifest?.totalBytes ?: 0L
    val byteCount: Long get() = manifest.totalBytes + speakerByteCount
    val installedByteCount: Long get() = _activeManifest.value.totalBytes + speakerByteCount

    val isReady: Boolean
        get() = _phase.value is ModelPhase.Ready

    val isSpeakerReady: Boolean
        get() = _speakerReady.value

    val readyFile: File?
        get() = (_phase.value as? ModelPhase.Ready)?.modelFile

    private var activeJob: Job? = null
    private var upgradeJob: Job? = null
    private var speakerJob: Job? = null

    private fun sameRelease(a: ModelManifest, b: ModelManifest): Boolean =
        a.modelID == b.modelID && a.revision == b.revision

    private fun hasValidGgufMagic(file: File): Boolean {
        val header = ByteArray(4)
        val read = runCatching {
            FileInputStream(file).use { it.read(header) }
        }.getOrDefault(-1)
        return read == 4 &&
            header[0] == 'G'.code.toByte() &&
            header[1] == 'G'.code.toByte() &&
            header[2] == 'U'.code.toByte() &&
            header[3] == 'F'.code.toByte()
    }

    private fun allFilesValidShape(m: ModelManifest): Boolean =
        m.files.all { spec ->
            val file = m.fileFor(modelsRoot, spec)
            file.isFile &&
                file.length() == spec.byteCount &&
                (!spec.path.endsWith(".gguf", ignoreCase = true) || hasValidGgufMagic(file))
        }

    private fun isValidReadyMarker(marker: File, m: ModelManifest): Boolean {
        if (!marker.isFile) return false
        val raw = runCatching { marker.readText().trim() }.getOrNull() ?: return false
        if (raw == "{}") return true
        if (!raw.startsWith("{") || !raw.endsWith("}")) return false
        val obj = runCatching { Json.parseToJsonElement(raw).jsonObject }.getOrNull() ?: return false
        fun matches(key: String, expected: String): Boolean {
            val value = obj[key] ?: return true
            return (value as? JsonPrimitive)?.contentOrNull == expected
        }
        return matches("modelID", m.modelID) && matches("revision", m.revision)
    }

    private fun isMarkerPresent(m: ModelManifest): Boolean =
        allFilesValidShape(m) && isValidReadyMarker(m.readyMarker(modelsRoot), m)

    private fun initialInstalledManifest(): ModelManifest? {
        if (isMarkerPresent(manifest)) return manifest
        return previousManifests.firstOrNull { isMarkerPresent(it) }
    }

    private suspend fun isManifestInstalled(m: ModelManifest): Boolean = withContext(ioDispatcher) {
        if (!allFilesValidShape(m)) return@withContext false
        val marker = m.readyMarker(modelsRoot)
        if (isValidReadyMarker(marker, m)) {
            return@withContext true
        }
        val allValidUnmarked = m.files.all { spec ->
            spec.sha256.isNotBlank() && ModelDownload.verifySha256(m.fileFor(modelsRoot, spec), spec.sha256)
        }
        if (allValidUnmarked) {
            // Without room for the marker the files are checked again next time.
            runCatching {
                marker.parentFile?.mkdirs()
                marker.writeText("""{"modelID":"${m.modelID}","revision":"${m.revision}"}""")
            }
            return@withContext true
        }
        false
    }

    /**
     * Deletes superseded model directories once [manifest] is active and open,
     * never touching [manifest]'s own revision or the speaker weights.
     */
    private suspend fun retirePreviousModels() = withContext(ioDispatcher) {
        for (prev in previousManifests) {
            if (sameRelease(prev, manifest)) continue
            if (prev.modelID == manifest.modelID) {
                File(File(modelsRoot, prev.modelID), prev.revision).deleteRecursively()
            } else {
                File(modelsRoot, prev.modelID).deleteRecursively()
            }
            prev.stagingDir(modelsRoot).deleteRecursively()
        }
    }

    /** Returns after the engine has opened the file, even with a ready marker on disk. */
    suspend fun refresh() {
        if (activeJob?.isActive == true || upgradeJob?.isCompleted == false) return
        if (_phase.value !is ModelPhase.Ready) {
            _phase.value = ModelPhase.Checking
        }
        val speakerInstalled = speakerManifest?.let { isManifestInstalled(it) } ?: false
        _speakerReady.value = speakerInstalled
        onSpeakerReadyChanged(speakerInstalled)

        val current = if (isManifestInstalled(manifest)) manifest.modelFile(modelsRoot) else null
        openInstalled(current)
    }

    // Verification proves the bytes are intact. The native engine can still
    // reject the model, after closing its old handle. Reopen a working voice
    // before reporting success and only retire the fallback after a good swap.
    private suspend fun openInstalled(current: File?, upgrade: Boolean = false) {
        var rejected = false
        suspend fun tryOpen(file: File): Boolean {
            currentCoroutineContext().ensureActive()
            return try {
                onReadyChanged(file)
                true
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                rejected = true
                false
            }
        }

        if (current != null && tryOpen(current)) {
            _activeManifest.value = manifest
            _upgradeAvailable.value = false
            _phase.value = ModelPhase.Ready(current)
            _upgradePhase.value = if (upgrade) ModelPhase.Ready(current) else ModelPhase.Absent
            retirePreviousModels()
            return
        }

        for (fallback in previousManifests) {
            if (sameRelease(fallback, manifest) || !isManifestInstalled(fallback)) continue
            val file = fallback.modelFile(modelsRoot)
            if (!tryOpen(file)) continue
            _activeManifest.value = fallback
            _upgradeAvailable.value = true
            _phase.value = ModelPhase.Ready(file)
            _upgradePhase.value = if (rejected) ModelPhase.Failed(ModelFailure.DAMAGED) else ModelPhase.Absent
            return
        }

        _activeManifest.value = manifest
        _upgradeAvailable.value = false
        _upgradePhase.value = ModelPhase.Absent
        _phase.value = if (rejected) ModelPhase.Failed(ModelFailure.DAMAGED) else ModelPhase.Absent
        onReadyChanged(null)
    }

    fun download() {
        vainTries = 0
        begin()
    }

    /** Takes up a download where it stopped: the network is back, or Android had to end the app. */
    fun resumeDownload() {
        if (!isReady || _upgradeAvailable.value) begin()
    }

    /** The person is back. Waiting for the network may be over long before Android tries again. */
    fun stopWaiting() {
        if (listOf(_phase.value, _upgradePhase.value).any { (it as? ModelPhase.Downloading)?.waiting == true }) begin()
    }

    private fun begin() {
        if (_upgradeAvailable.value && _phase.value is ModelPhase.Ready) {
            downloadUpgrade()
            return
        }
        if (activeJob?.isActive == true || upgradeJob?.isCompleted == false) return
        activeJob = fetch(_phase, after = activeJob, upgrade = false)
    }

    /**
     * Downloads [manifest] in the background while an already-installed previous
     * model keeps offline dictation working. Only swaps the engine and retires
     * the previous files after the new download verifies cleanly.
     */
    fun downloadUpgrade() {
        if (upgradeJob?.isCompleted == false || activeJob?.isActive == true) return
        if (_phase.value !is ModelPhase.Ready || !_upgradeAvailable.value) return
        upgradeJob = fetch(_upgradePhase, after = upgradeJob, upgrade = true)
    }

    /** How often in a row a download stopped without a single new byte. */
    private var vainTries = 0

    /**
     * Downloads what is missing and opens it, and tells [state] about it. One that was cancelled ends first.
     * [state] says so before this returns: Android's job looks at it at once, and ends when nothing is under way.
     */
    private fun fetch(state: MutableStateFlow<ModelPhase>, after: Job?, upgrade: Boolean): Job {
        fun begins(total: Long) {
            val had = state.value as? ModelPhase.Downloading
            state.value = ModelPhase.Downloading(had?.received ?: 0L, total)
        }
        begins(manifest.totalBytes + if (_speakerReady.value) 0L else speakerByteCount)
        return scope.launch { fetchFrom(state, after, upgrade, ::begins) }
    }

    private suspend fun fetchFrom(
        state: MutableStateFlow<ModelPhase>,
        after: Job?,
        upgrade: Boolean,
        begins: (total: Long) -> Unit,
    ) {
        val speaker = speakerManifest
        val needsSpeaker = speaker != null && !isManifestInstalled(speaker)
        val speakerBytes = if (needsSpeaker) speaker.totalBytes else 0L
        val total = manifest.totalBytes + speakerBytes
        after?.join()
        begins(total)
        val goesOn = keeper.begin(total)
        var from = -1L
        fun heard(received: Long) {
            if (from < 0L) from = received
            if (received > from) vainTries = 0
            state.value = ModelPhase.Downloading(received, total)
        }
        try {
            // Download the small speaker weights first so Voice Lock can
            // start teaching while the larger speech model downloads.
            if (needsSpeaker) {
                _speakerDownloading.value = true
                try {
                    downloader(speaker, modelsRoot, { received, _ -> heard(received) }, { heard(speakerBytes) })
                    _speakerReady.value = true
                    onSpeakerReadyChanged(true)
                } finally {
                    _speakerDownloading.value = false
                }
            }
            val installed = downloader(
                manifest,
                modelsRoot,
                { received, _ -> heard(speakerBytes + received) },
                { state.value = ModelPhase.Verifying },
            )
            currentCoroutineContext().ensureActive()
            // Once a verified replacement starts opening, finish the swap
            // even if the download task is cancelled during native I/O.
            if (upgrade) withContext(NonCancellable) { openInstalled(installed, upgrade = true) } else openInstalled(installed)
        } catch (_: CancellationException) {
            state.value = ModelPhase.Absent
        } catch (t: Throwable) {
            val reason = failureOf(t)
            val networkAway = reason == ModelFailure.DOWNLOAD_STOPPED && t !is ServerRefusedException
            state.value = if (goesOn && networkAway && ++vainTries < VAIN_TRIES) {
                (state.value as? ModelPhase.Downloading ?: ModelPhase.Downloading(0L, total)).copy(waiting = true)
            } else {
                ModelPhase.Failed(reason)
            }
        } finally {
            if ((state.value as? ModelPhase.Downloading)?.waiting != true) keeper.end()
        }
    }

    private fun failureOf(error: Throwable): ModelFailure = when {
        error is ModelDamagedException -> ModelFailure.DAMAGED
        error.meansFullDisk() -> ModelFailure.NO_SPACE
        else -> ModelFailure.DOWNLOAD_STOPPED
    }

    fun downloadSpeakerModel() {
        val speaker = speakerManifest ?: return
        if (speakerJob?.isActive == true || activeJob?.isActive == true || upgradeJob?.isActive == true) return
        speakerJob = scope.launch {
            _speakerDownloading.value = true
            _speakerFailure.value = null
            try {
                downloader(
                    speaker,
                    modelsRoot,
                    { _, _ -> },
                    {},
                )
                _speakerReady.value = true
                onSpeakerReadyChanged(true)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Throwable) {
                _speakerReady.value = isManifestInstalled(speaker)
                if (!_speakerReady.value) _speakerFailure.value = failureOf(failure)
            } finally {
                _speakerDownloading.value = false
            }
        }
    }

    fun cancelUpgrade() {
        upgradeJob?.cancel()
        keeper.end()
        _upgradePhase.value = ModelPhase.Absent
    }

    fun cancelDownload() {
        activeJob?.cancel()
        upgradeJob?.cancel()
        keeper.end()
        _upgradePhase.value = ModelPhase.Absent
        if (_phase.value !is ModelPhase.Ready) {
            _phase.value = ModelPhase.Absent
        }
    }

    fun removeModel() {
        val pending = listOfNotNull(activeJob, upgradeJob, speakerJob)
        pending.forEach { it.cancel() }
        keeper.end()
        _phase.value = ModelPhase.Removing
        activeJob = scope.launch {
            // A native open may still be in flight. Do not let it republish a
            // ready file after the user has removed it.
            pending.forEach { it.join() }
            onReadyChanged(null)
            withContext(ioDispatcher) {
                File(modelsRoot, manifest.modelID).deleteRecursively()
                manifest.stagingDir(modelsRoot).deleteRecursively()
                for (prev in previousManifests) {
                    File(modelsRoot, prev.modelID).deleteRecursively()
                    prev.stagingDir(modelsRoot).deleteRecursively()
                }
            }
            _activeManifest.value = manifest
            _upgradeAvailable.value = false
            _upgradePhase.value = ModelPhase.Absent
            _phase.value = ModelPhase.Absent
        }
    }

    private companion object {
        const val VAIN_TRIES = 5
    }
}
