package com.waiwai.openramble.model

import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicReference

/**
 * Local-only store for takes and their WAV recordings under `filesDir/takes/`.
 * Atomic writes keep metadata safe against process kills. [disk] is one thread
 * that writes: what is asked first is done first. [reader] reads the list, away
 * from the thread that draws. Whoever changes the list before it is there reads it
 * first, so a dictation spoken right at the start joins the others.
 */
class TakeStore(
    private val rootDir: File,
    private val disk: Executor = Executor { it.run() },
    private val reader: Executor = Executor { it.run() },
) {
    private val json = Json {
        ignoreUnknownKeys = true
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

    /** The take that was deleted last, whole, for as long as it can be put back. */
    private var removed: Take? = null

    /** The list could not be read, so a file that is not in it proves nothing. */
    private var listUnreadable = false

    @Volatile
    private var loaded = false

    private val _ready = MutableStateFlow(false)

    /** The list has been read and put in order. Until then an empty one means nothing. */
    val ready: StateFlow<Boolean> = _ready.asStateFlow()

    /** Sound written since the app started. It is nobody's leftover, though the list may not name it yet. */
    private val ownSound = HashSet<String>()

    private val _unsaved = MutableStateFlow(false)

    /** The newest list is not on the disk, most likely because the disk is full. The next change tries again. */
    val unsaved: StateFlow<Boolean> = _unsaved.asStateFlow()

    /** The list as it should be on the disk. Several changes in a row are written once. */
    private val waiting = AtomicReference<List<Take>?>(null)

    init {
        reader.execute(::load)
    }

    /** Puts the list in order once it is read, and then shows it. */
    fun open(putInOrder: () -> Unit) = reader.execute {
        load()
        runCatching(putInOrder)
        _ready.value = true
    }

    fun audioFileFor(take: Take): File? {
        val name = take.audioFileName ?: return null
        val file = File(rootDir, name)
        return if (file.exists()) file else null
    }

    fun newAudioFile(id: String): File {
        rootDir.mkdirs()
        return own(File(rootDir, "$id.wav"))
    }

    private fun own(sound: File): File = sound.also { synchronized(ownSound) { ownSound += it.name } }

    private fun isLeftover(sound: File): Boolean = synchronized(ownSound) { sound.name !in ownSound }

    /** Sound that must not outlive the app: what is left of it is deleted at the next start. */
    fun newTemporaryAudioFile(id: String): File = newAudioFile("$TEMPORARY$id")

    /** Marks a recording for deletion at the next start, should the app be ended before it is deleted here. */
    fun setAside(audio: File): File {
        val aside = own(File(rootDir, TEMPORARY + audio.name))
        return if (audio.renameTo(aside)) aside else audio
    }

    /** Takes [setAside] back. */
    fun takeBack(audio: File): File {
        val back = own(File(rootDir, audio.name.removePrefix(TEMPORARY)))
        // It could not even be marked.
        if (back == audio) return audio
        // It was only marked, and never left its place.
        if (back.exists()) return back.also { audio.delete() }
        return if (audio.renameTo(back)) back else audio
    }

    /** The same for sound that is being written down now, and is still needed under its name. */
    private fun mark(audio: File) {
        runCatching { own(File(rootDir, TEMPORARY + audio.name)).createNewFile() }
    }

    fun take(id: String): Take? =
        _takes.value.firstOrNull { it.id == id } ?: _temporary.value.firstOrNull { it.id == id }

    /** A take of the list, or the deleted one while it can be put back: what works on it goes on. */
    @Synchronized
    fun takeOrRemoved(id: String): Take? = take(id) ?: removed?.takeIf { it.id == id }

    fun isTemporary(id: String): Boolean = _temporary.value.any { it.id == id }

    @Synchronized
    fun addTemporary(take: Take) {
        _temporary.value = listOf(take) + _temporary.value.filterNot { it.id == take.id }
    }

    /** Writes a paused recording down. It joins the list only if the app is ended before [release]. */
    @Synchronized
    fun hold(take: Take) {
        load()
        held = take
        commit(_takes.value)
    }

    @Synchronized
    fun release() {
        load()
        if (held == null) return
        held = null
        commit(_takes.value)
    }

    /**
     * Puts recordings that were cut off before they were written down back in the list, to be tried again.
     * Nothing is deleted when the list itself could not be read.
     */
    @Synchronized
    fun recoverUnlisted() {
        load()
        val listed = _takes.value.mapNotNullTo(HashSet()) { it.audioFileName }
        val lost = rootDir.listFiles { file -> file.extension == "wav" && file.name !in listed && isLeftover(file) }.orEmpty()
        val recovered = lost.mapNotNull { file ->
            // A longer name is two joined parts, and each part has a take of its own.
            val id = file.nameWithoutExtension
            val own = listUnreadable || (id.length == ID_LENGTH && take(id) == null)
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
        load()
        if (held?.id == take.id) held = null
        val updated = listOf(take) + _takes.value.filterNot { it.id == take.id }
        commit(updated)
    }

    @Synchronized
    fun update(id: String, transform: (Take) -> Take) {
        if (isTemporary(id)) {
            _temporary.value = _temporary.value.map { if (it.id == id) transform(it) else it }
            return
        }
        load()
        if (removed?.id == id) {
            removed = removed?.let(transform)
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
        load()
        val existing = _takes.value.firstOrNull { it.id == id }
        val updated = _takes.value.filterNot { it.id == id }
        commit(updated)
        existing?.let { deleteAudio(listOf(it)) }
    }

    /**
     * Deletes a take, which [putBack] can undo until [forgetRemoved], or until the next one is removed.
     * If the app is ended before that, it stays deleted. False when there is no such take.
     */
    @Synchronized
    fun remove(id: String): Boolean {
        load()
        forgetRemoved()
        val take = _takes.value.firstOrNull { it.id == id } ?: return false
        commit(_takes.value.filterNot { it.id == id })
        removed = take
        take.audioFileName?.let { name ->
            val sound = File(rootDir, name)
            disk.execute { if (take.state == TakeState.WRITING) mark(sound) else setAside(sound) }
        }
        return true
    }

    /** Puts the take that was removed last back, as it was. */
    @Synchronized
    fun putBack() {
        val take = removed ?: return
        removed = null
        take.audioFileName?.let { name -> disk.execute { takeBack(File(rootDir, TEMPORARY + name)) } }
        commit(_takes.value + take)
    }

    @Synchronized
    fun forgetRemoved() {
        val take = removed ?: return
        removed = null
        take.audioFileName?.let { name ->
            deleteLater(File(rootDir, name))
            deleteLater(File(rootDir, TEMPORARY + name))
        }
    }

    @Synchronized
    fun clearAll() {
        load()
        forgetRemoved()
        val old = _takes.value
        commit(emptyList())
        deleteAudio(old)
    }

    @Synchronized
    fun enforceLimit(maxCount: Int) {
        if (maxCount <= 0 || _takes.value.size <= maxCount) return
        val sorted = _takes.value.sortedByDescending { it.createdAtMs }
        val keep = sorted.take(maxCount)
        val drop = sorted.drop(maxCount)
        commit(keep)
        deleteAudio(drop)
    }

    @Synchronized
    fun pruneOlderThan(maxAgeMs: Long, nowMs: Long = System.currentTimeMillis()) {
        val cutoff = nowMs - maxAgeMs
        val current = _takes.value
        val drop = current.filter { it.state != TakeState.WRITING && it.createdAtMs < cutoff }
        if (drop.isEmpty()) return
        val dropIds = drop.mapTo(HashSet()) { it.id }
        commit(current.filterNot { it.id in dropIds })
        deleteAudio(drop)
    }

    /** Reads the list once. Whoever comes second waits until the first is done. */
    @Synchronized
    private fun load() {
        if (loaded) return
        loaded = true
        rootDir.mkdirs()
        rootDir.listFiles { file -> file.name.startsWith(TEMPORARY) && isLeftover(file) }?.forEach { file ->
            File(rootDir, file.name.removePrefix(TEMPORARY)).delete()
            file.delete()
        }
        if (!indexFile.exists()) return
        val parsed = runCatching {
            json.decodeFromString<List<Take>>(indexFile.readText())
        }.getOrElse {
            listUnreadable = true
            emptyList()
        }
        // Any take left mid-writing when the app was killed can be retried cleanly.
        val recovered = parsed.map { take ->
            if (take.state == TakeState.WRITING && take.text.isNotBlank()) {
                // It was being written again, and has the words it had.
                take.copy(state = TakeState.WRITTEN)
            } else if (take.state == TakeState.WRITING) {
                // A recording that went on after a pause is longer than its file says.
                val seconds = take.audioFileName
                    ?.takeIf { take.isRecorded }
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

    /** Deletes [file] after the list that no longer names it is on the disk. */
    fun deleteLater(file: File) {
        disk.execute {
            file.delete()
            // There may be room for the list now.
            if (_unsaved.value) waiting.get()?.let(::write)
        }
    }

    private fun deleteAudio(takes: List<Take>) {
        for (take in takes) take.audioFileName?.let { deleteLater(File(rootDir, it)) }
    }

    private fun commit(items: List<Take>) {
        val sorted = items.sortedByDescending { it.createdAtMs }
        _takes.value = sorted
        waiting.set(listOfNotNull(held) + sorted)
        disk.execute { waiting.get()?.let(::write) }
    }

    /** A disk that is full must not end the app: the list stays in memory, and the old file stays whole. */
    private fun write(items: List<Take>) {
        val written = runCatching {
            rootDir.mkdirs()
            val tmp = File(rootDir, "takes.json.tmp")
            tmp.writeText(json.encodeToString(items))
            check(tmp.renameTo(indexFile)) { "the list could not be put in place" }
        }.isSuccess
        if (written) waiting.compareAndSet(items, null)
        _unsaved.value = !written
    }

    private companion object {
        const val TEMPORARY = "temp-"
        const val ID_LENGTH = 36
        const val SHORTEST_SEC = 0.25
    }
}
