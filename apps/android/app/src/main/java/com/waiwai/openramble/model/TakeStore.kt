package com.waiwai.openramble.model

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

    init {
        rootDir.mkdirs()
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

    fun take(id: String): Take? = _takes.value.firstOrNull { it.id == id }

    @Synchronized
    fun add(take: Take) {
        val updated = listOf(take) + _takes.value.filterNot { it.id == take.id }
        commit(updated)
    }

    @Synchronized
    fun update(id: String, transform: (Take) -> Take) {
        val updated = _takes.value.map { if (it.id == id) transform(it) else it }
        commit(updated)
    }

    @Synchronized
    fun delete(id: String) {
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
        }.getOrElse { emptyList() }
        // Any take left mid-writing when the app was killed can be retried cleanly.
        val recovered = parsed.map { take ->
            if (take.state == TakeState.WRITING) {
                take.copy(state = TakeState.FAILED, failure = TakeFailure.INTERRUPTED)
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
        tmp.writeText(json.encodeToString(sorted))
        if (!tmp.renameTo(indexFile)) {
            indexFile.writeText(tmp.readText())
            tmp.delete()
        }
    }
}
