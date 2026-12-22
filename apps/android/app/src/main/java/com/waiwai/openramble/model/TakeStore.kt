package com.waiwai.openramble.model

import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

/**
 * Local-only store for takes and their WAV recordings under `filesDir/takes/`.
 * Atomic writes keep metadata safe against process kills.
 */
class TakeStore(
    private val rootDir: File,
) {
    private val json = Json {
        ignoreUnknownKeys = true
        prettyPrint = true
        encodeDefaults = true
    }

    private val indexFile: File
        get() = File(rootDir, "takes.json")

    private val _takes = MutableStateFlow<List<Take>>(emptyList())
    val takes: StateFlow<List<Take>> = _takes.asStateFlow()

    private val _temporary = MutableStateFlow<List<Take>>(emptyList())

    /** Takes shown once and never kept: they are in no list and never in `takes.json`. */
    val temporary: StateFlow<List<Take>> = _temporary.asStateFlow()

    /** The recording that is paused now. It is written down, so that nothing is lost if the app is ended. */
    private var held: Take? = null

    /** The list could not be read, so a file that is not in it proves nothing. */
    private var listUnreadable = false

    init {
        rootDir.mkdirs()
        rootDir.listFiles { file -> file.name.startsWith(TEMPORARY) }?.forEach { it.delete() }
        load()
    }

    fun audioFileFor(take: Take): File? {
        val name = take.audioFileName ?: return null
        val file = File(rootDir, name)
        return if (file.exists()) file else null
    }

    fun newAudioFile(id: String): File {
        rootDir.mkdirs()
        return File(rootDir, "$id.wav")
    }

    /** Sound that must not outlive the app: what is left of it is deleted at the next start. */
    fun newTemporaryAudioFile(id: String): File = newAudioFile("$TEMPORARY$id")

    /** Marks a recording for deletion at the next start, should the app be ended before it is deleted here. */
    fun setAside(audio: File): File {
        val aside = File(rootDir, TEMPORARY + audio.name)
        return if (audio.renameTo(aside)) aside else audio
    }

    /** Takes [setAside] back. */
    fun takeBack(audio: File): File {
        val back = File(rootDir, audio.name.removePrefix(TEMPORARY))
        return if (audio.renameTo(back)) back else audio
    }

    fun take(id: String): Take? =
        _takes.value.firstOrNull { it.id == id } ?: _temporary.value.firstOrNull { it.id == id }

    fun isTemporary(id: String): Boolean = _temporary.value.any { it.id == id }

    @Synchronized
    fun addTemporary(take: Take) {
        _temporary.value = listOf(take) + _temporary.value.filterNot { it.id == take.id }
    }

    /** Writes a paused recording down. It joins the list only if the app is ended before [release]. */
    @Synchronized
    fun hold(take: Take) {
        held = take
        commit(_takes.value)
    }

    @Synchronized
    fun release() {
        if (held == null) return
        held = null
        commit(_takes.value)
    }

    /**
     * Puts recordings that were cut off before they were written down back in the list, to be tried again.
     * Without [keep] they are deleted. Nothing is deleted when the list itself could not be read.
     */
    @Synchronized
    fun recoverUnlisted(keep: Boolean) {
        val listed = _takes.value.mapNotNullTo(HashSet()) { it.audioFileName }
        val lost = rootDir.listFiles { file -> file.extension == "wav" && file.name !in listed }.orEmpty()
        val recovered = lost.mapNotNull { file ->
            // A longer name is two joined parts, and each part has a take of its own.
            val id = file.nameWithoutExtension
            val own = keep && (listUnreadable || (id.length == ID_LENGTH && take(id) == null))
            val seconds = if (own) WavFile.repair(file) else null
            if (seconds == null || seconds < SHORTEST_SEC) {
                if (!listUnreadable) file.delete()
                null
            } else {
                Take(
                    id = id,
                    createdAtMs = file.lastModified(),
                    durationSec = seconds,
                    audioFileName = file.name,
                    state = TakeState.FAILED,
                    failure = TakeFailure.INTERRUPTED,
                )
            }
        }
        if (recovered.isNotEmpty()) commit(_takes.value + recovered)
    }

    @Synchronized
    fun add(take: Take) {
        if (held?.id == take.id) held = null
        val updated = listOf(take) + _takes.value.filterNot { it.id == take.id }
        commit(updated)
    }

    /**
     * Adds takes made elsewhere and returns how many it took. Nothing already here gives way to them:
     * under a limit they fill only what is still free, the newest first, and one older than [maxAgeMs]
     * would be gone at the next take, so it does not come in at all.
     */
    @Synchronized
    fun merge(
        incoming: List<Take>,
        maxCount: Int = 0,
        maxAgeMs: Long? = null,
        nowMs: Long = System.currentTimeMillis(),
    ): Int {
        // The Mac and the iPhone write ids in capitals, and a take can come back under another id.
        val ids = _takes.value.mapTo(HashSet()) { it.id.lowercase() }
        val known = _takes.value.mapTo(HashSet()) { it.text.trim() to it.createdAtMs / 1_000 }
        val oldest = maxAgeMs?.let { nowMs - it } ?: Long.MIN_VALUE
        val fresh = incoming
            .sortedByDescending { it.createdAtMs }
            .filter { it.createdAtMs >= oldest }
            .filter { ids.add(it.id.lowercase()) && known.add(it.text.trim() to it.createdAtMs / 1_000) }
        val free = if (maxCount > 0) (maxCount - _takes.value.size).coerceAtLeast(0) else fresh.size
        val added = fresh.take(free)
        if (added.isNotEmpty()) commit(_takes.value + added)
        return added.size
    }

    @Synchronized
    fun update(id: String, transform: (Take) -> Take) {
        if (isTemporary(id)) {
            _temporary.value = _temporary.value.map { if (it.id == id) transform(it) else it }
            return
        }
        val updated = _takes.value.map { if (it.id == id) transform(it) else it }
        commit(updated)
    }

    @Synchronized
    fun delete(id: String) {
        _temporary.value.firstOrNull { it.id == id }?.let { shown ->
            _temporary.value = _temporary.value.filterNot { it.id == id }
            shown.audioFileName?.let { File(rootDir, it).delete() }
            return
        }
        val existing = _takes.value.firstOrNull { it.id == id }
        val updated = _takes.value.filterNot { it.id == id }
        commit(updated)
        existing?.audioFileName?.let { File(rootDir, it).delete() }
    }

    @Synchronized
    fun clearAll() {
        val old = _takes.value
        commit(emptyList())
        for (take in old) {
            take.audioFileName?.let { File(rootDir, it).delete() }
        }
    }

    @Synchronized
    fun enforceLimit(maxCount: Int) {
        if (maxCount <= 0 || _takes.value.size <= maxCount) return
        val sorted = _takes.value.sortedByDescending { it.createdAtMs }
        val keep = sorted.take(maxCount)
        val drop = sorted.drop(maxCount)
        commit(keep)
        for (take in drop) {
            take.audioFileName?.let { File(rootDir, it).delete() }
        }
    }

    @Synchronized
    fun pruneOlderThan(maxAgeMs: Long, nowMs: Long = System.currentTimeMillis()) {
        val cutoff = nowMs - maxAgeMs
        val current = _takes.value
        val drop = current.filter { it.state != TakeState.WRITING && it.createdAtMs < cutoff }
        if (drop.isEmpty()) return
        val dropIds = drop.mapTo(HashSet()) { it.id }
        commit(current.filterNot { it.id in dropIds })
        for (take in drop) {
            take.audioFileName?.let { File(rootDir, it).delete() }
        }
    }

    private fun load() {
        if (!indexFile.exists()) {
            _takes.value = emptyList()
            return
        }
        val parsed = runCatching {
            json.decodeFromString<List<Take>>(indexFile.readText())
        }.getOrElse {
            listUnreadable = true
            emptyList()
        }
        // Any take left mid-writing when the app was killed can be retried cleanly.
        val recovered = parsed.map { take ->
            if (take.state == TakeState.WRITING) {
                // A recording that went on after a pause is longer than its file says.
                val seconds = take.audioFileName
                    ?.takeIf { take.sourceKind == RECORDED }
                    ?.let { WavFile.repair(File(rootDir, it)) }
                take.copy(
                    state = TakeState.FAILED,
                    failure = TakeFailure.INTERRUPTED,
                    durationSec = seconds ?: take.durationSec,
                )
            } else {
                take
            }
        }
        _takes.value = recovered.sortedByDescending { it.createdAtMs }
    }

    private fun commit(items: List<Take>) {
        val sorted = items.sortedByDescending { it.createdAtMs }
        _takes.value = sorted
        rootDir.mkdirs()
        val tmp = File(rootDir, "takes.json.tmp")
        tmp.writeText(json.encodeToString(listOfNotNull(held) + sorted))
        if (!tmp.renameTo(indexFile)) {
            indexFile.writeText(tmp.readText())
            tmp.delete()
        }
    }

    private companion object {
        const val TEMPORARY = "temp-"
        const val RECORDED = "dictation"
        const val ID_LENGTH = 36
        const val SHORTEST_SEC = 0.25
    }
}
