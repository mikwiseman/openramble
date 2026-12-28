package com.waiwai.openramble.model

import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.File
import java.io.IOException
import java.util.concurrent.Executor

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
    private val indexFile = File(rootDir, "takes.json")
    private val list = TakeFile(indexFile)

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

    private enum class PendingAudioOp { SET_ASIDE, MARK, RESTORE }

    /** Index snapshot and audio file transitions belonging to the same revision. */
    private val writeLock = Any()
    private var waiting: List<Take>? = null
    private val pendingAudioOps = LinkedHashMap<File, PendingAudioOp>()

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
        if (audio.name.startsWith(TEMPORARY)) return audio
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
        if (audio.name.startsWith(TEMPORARY)) return
        runCatching { own(File(rootDir, TEMPORARY + audio.name)).createNewFile() }
    }

    /** Stages a hide or marker under [writeLock] so it applies with the same index revision. */
    private fun stageHide(file: File, keepName: Boolean) {
        val next = if (keepName) PendingAudioOp.MARK else PendingAudioOp.SET_ASIDE
        val current = pendingAudioOps[file]
        pendingAudioOps[file] = if (current == PendingAudioOp.MARK && next == PendingAudioOp.SET_ASIDE) {
            PendingAudioOp.MARK
        } else {
            next
        }
    }

    private fun stageRestore(file: File) {
        pendingAudioOps[file] = PendingAudioOp.RESTORE
    }

    private fun applyAudioOps(ops: List<Pair<File, PendingAudioOp>>) {
        for ((file, op) in ops) {
            when (op) {
                PendingAudioOp.MARK -> mark(file)
                PendingAudioOp.SET_ASIDE -> if (file.exists() && setAside(file) == file) mark(file)
                PendingAudioOp.RESTORE -> takeBack(File(rootDir, TEMPORARY + file.name))
            }
        }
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

    /**
     * Publishes decoded import audio from its temporary file only while [id] still exists.
     * Deletes [tempFile] and returns `false` if the import was already cleared.
     */
    @Synchronized
    fun publishAudio(id: String, tempFile: File, durationSec: Double): Boolean {
        if (isTemporary(id)) {
            _temporary.value = _temporary.value.map {
                if (it.id == id) it.copy(audioFileName = tempFile.name, durationSec = durationSec) else it
            }
            return true
        }
        load()
        val live = _takes.value.any { it.id == id }
        val isRemoved = !live && removed?.id == id
        if (!live && !isRemoved) {
            tempFile.delete()
            return false
        }
        val finalFile = own(File(rootDir, "$id.wav"))
        if (isRemoved) {
            // Mark before exposing the UUID filename so a crash before Undo expires cannot recover it.
            val marker = own(File(rootDir, TEMPORARY + finalFile.name))
            runCatching { marker.createNewFile() }
            if (!marker.exists()) {
                tempFile.delete()
                throw IOException("Could not mark deleted import audio")
            }
        }
        if (!tempFile.renameTo(finalFile)) {
            if (isRemoved) File(rootDir, TEMPORARY + finalFile.name).delete()
            tempFile.delete()
            throw IOException("Could not publish decoded audio")
        }
        if (isRemoved) {
            removed = removed?.copy(audioFileName = finalFile.name, durationSec = durationSec)
            return true
        }
        val updated = _takes.value.map {
            if (it.id == id) it.copy(audioFileName = finalFile.name, durationSec = durationSec) else it
        }
        commit(updated)
        return true
    }

    /**
     * Commits a continuation onto [id] only while [id] (and [consumeId], when given) are still live.
     * Promotes [joinedAudio] from its temporary name and hides superseded and consumed audio in the
     * same revision as the updated index so a crash cannot recover them.
     */
    @Synchronized
    fun merge(
        id: String,
        consumeId: String? = null,
        joinedAudio: File? = null,
        transform: (Take, String?) -> Take,
    ): Take? {
        load()
        val target = _takes.value.firstOrNull { it.id == id } ?: return null
        val consumed = if (consumeId != null) {
            _takes.value.firstOrNull { it.id == consumeId } ?: return null
        } else {
            null
        }
        val promoted = if (joinedAudio != null) {
            val dest = own(File(rootDir, joinedAudio.name.removePrefix(TEMPORARY)))
            if (joinedAudio == dest || joinedAudio.renameTo(dest)) dest else return null
        } else {
            null
        }
        val updated = transform(target, promoted?.name)
        val superseded = target.audioFileName
            ?.takeIf { it != updated.audioFileName }
            ?.let { File(rootDir, it) }
        val consumedAudio = consumed?.audioFileName?.let { File(rootDir, it) }
        val next = _takes.value
            .filterNot { it.id == consumeId }
            .map { if (it.id == id) updated else it }
        commit(next) {
            superseded?.let { stageHide(it, keepName = false) }
            consumedAudio?.let { stageHide(it, keepName = true) }
        }
        superseded?.let(::deleteLater)
        consumedAudio?.let(::deleteLater)
        return updated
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
        // Keep the original filename until deleteLater runs, while marking it for cleanup on crash.
        commit(updated) {
            existing?.audioFileName?.let { stageHide(File(rootDir, it), keepName = true) }
        }
        existing?.let { deleteAudio(listOf(it)) }
    }

    /** The same for many takes of the list: it is put in order and written once for all of them. */
    @Synchronized
    fun delete(ids: Set<String>) {
        load()
        val (gone, kept) = _takes.value.partition { it.id in ids }
        if (gone.isEmpty()) return
        commit(kept) {
            for (take in gone) {
                take.audioFileName?.let { stageHide(File(rootDir, it), keepName = take.state == TakeState.WRITING) }
            }
        }
        deleteAudio(gone)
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
        commit(_takes.value.filterNot { it.id == id }) {
            take.audioFileName?.let { name ->
                stageHide(File(rootDir, name), keepName = take.state == TakeState.WRITING)
            }
        }
        removed = take
        return true
    }

    /** Puts the take that was removed last back, as it was. */
    @Synchronized
    fun putBack() {
        val take = removed ?: return
        removed = null
        commit(_takes.value + take) {
            take.audioFileName?.let { name -> stageRestore(File(rootDir, name)) }
        }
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
    fun clearAll(
        keepReading: Set<String> = emptySet(),
        extraFiles: Collection<File> = emptyList(),
        keepHeld: Boolean = true,
    ) {
        load()
        forgetRemoved()
        val shown = _temporary.value
        _temporary.value = emptyList()
        if (!keepHeld) held = null
        val old = _takes.value
        val listedNames = old.mapNotNullTo(HashSet()) { it.audioFileName }
        val extraNames = extraFiles.mapTo(HashSet()) { it.name }
        val heldName = held?.audioFileName
        val leftovers = rootDir.listFiles { file ->
            file.extension == "wav" && !file.name.startsWith(TEMPORARY) &&
                file.name !in listedNames && file.name !in extraNames &&
                file.name != heldName && isLeftover(file)
        }.orEmpty()
        listUnreadable = false
        // Persist deletion intent in the same revision as the empty index so a crash cannot resurrect audio.
        commit(emptyList()) {
            for (take in old) {
                take.audioFileName?.let { name ->
                    stageHide(File(rootDir, name), keepName = take.id in keepReading)
                }
            }
            for (file in extraFiles) stageHide(file, keepName = true)
            for (file in leftovers) stageHide(file, keepName = false)
        }
        deleteAudio(old.filterNot { it.id in keepReading })
        for (take in shown) take.audioFileName?.let { deleteLater(File(rootDir, it)) }
        for (file in leftovers) deleteLater(file)
    }

    @Synchronized
    fun pruneOlderThan(maxAgeMs: Long, nowMs: Long = System.currentTimeMillis()) {
        val cutoff = nowMs - maxAgeMs
        val current = _takes.value
        val drop = current.filter { it.state != TakeState.WRITING && it.createdAtMs < cutoff }
        if (drop.isEmpty()) return
        val dropIds = drop.mapTo(HashSet()) { it.id }
        commit(current.filterNot { it.id in dropIds }) {
            for (take in drop) {
                take.audioFileName?.let { stageHide(File(rootDir, it), keepName = false) }
            }
        }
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
        val parsed = runCatching(list::read).getOrElse {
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
            if (!file.name.startsWith(TEMPORARY)) File(rootDir, TEMPORARY + file.name).delete()
            // There may be room for the list now.
            if (_unsaved.value) flushWrite()
        }
    }

    private fun deleteAudio(takes: List<Take>) {
        for (take in takes) take.audioFileName?.let { deleteLater(File(rootDir, it)) }
    }

    private fun commit(items: List<Take>, stageOps: () -> Unit = {}) {
        val sorted = items.sortedByDescending { it.createdAtMs }
        _takes.value = sorted
        val snapshot = listOfNotNull(held) + sorted
        synchronized(writeLock) {
            stageOps()
            waiting = snapshot
        }
        disk.execute(::flushWrite)
    }

    /** A disk that is full must not end the app: the list stays in memory, and the old file stays whole. */
    private fun flushWrite() {
        val (items, ops) = synchronized(writeLock) {
            val current = waiting ?: return
            val batch: List<Pair<File, PendingAudioOp>> = if (pendingAudioOps.isEmpty()) {
                emptyList()
            } else {
                pendingAudioOps.entries.map { it.key to it.value }.also { pendingAudioOps.clear() }
            }
            current to batch
        }
        applyAudioOps(ops)
        val written = runCatching { list.write(items) }.isSuccess
        synchronized(writeLock) {
            if (written && waiting === items) waiting = null
        }
        _unsaved.value = !written
    }

    private companion object {
        const val TEMPORARY = "temp-"
        const val ID_LENGTH = 36
        const val SHORTEST_SEC = 0.25
    }
}
