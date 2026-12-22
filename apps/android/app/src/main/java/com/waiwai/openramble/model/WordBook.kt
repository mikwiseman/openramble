package com.waiwai.openramble.model

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.util.UUID
import java.util.concurrent.Executor

@Serializable
data class DictionaryReplacement(
    val id: String = UUID.randomUUID().toString(),
    val spoken: String,
    val written: String,
    val inflects: Boolean = true,
    val noAcousticBoost: Boolean = false,
    val allowsPhoneticMatching: Boolean = true,
)

@Serializable
data class VoiceSnippet(
    val id: String = UUID.randomUUID().toString(),
    val trigger: String,
    val expansion: String,
)

data class DictionaryBundle(
    val replacements: List<DictionaryReplacement>,
    val snippets: List<VoiceSnippet> = emptyList(),
)

data class DictionaryMergeResult(
    val replacements: List<DictionaryReplacement>,
    val snippets: List<VoiceSnippet>,
    val added: Int,
    val updated: Int,
)

/** The file of the dictionary: the `DictionaryTransfer` v1 envelope, as on the Mac and iPhone. */
object DictionaryTransfer {
    const val CURRENT_VERSION = 1

    @Serializable
    private data class Envelope(
        val openRambleDictionary: Int,
        val replacements: List<Entry> = emptyList(),
        val snippets: List<SnippetEntry>? = null,
    )

    @Serializable
    private data class Entry(
        val spoken: String,
        val written: String,
        val inflects: Boolean? = null,
        val noAcousticBoost: Boolean? = null,
        val allowsPhoneticMatching: Boolean? = null,
    )

    @Serializable
    private data class SnippetEntry(
        val trigger: String,
        val expansion: String,
    )

    private val json = Json {
        prettyPrint = true
        encodeDefaults = false
        ignoreUnknownKeys = true
    }

    fun export(
        replacements: List<DictionaryReplacement>,
        snippets: List<VoiceSnippet> = emptyList(),
    ): String {
        val env = Envelope(
            openRambleDictionary = CURRENT_VERSION,
            replacements = replacements.map { r ->
                Entry(
                    spoken = r.spoken,
                    written = r.written,
                    inflects = if (r.inflects) null else false,
                    noAcousticBoost = if (r.noAcousticBoost) true else null,
                    allowsPhoneticMatching = if (r.allowsPhoneticMatching) null else false,
                )
            },
            snippets = snippets.takeIf { it.isNotEmpty() }?.map {
                SnippetEntry(trigger = it.trigger, expansion = it.expansion)
            },
        )
        return json.encodeToString(env)
    }

    /** Throws when [rawJson] is something else, or was written by a newer Ramble. */
    fun readBundle(rawJson: String): DictionaryBundle {
        val env = json.decodeFromString<Envelope>(rawJson)
        require(env.openRambleDictionary <= CURRENT_VERSION) { "a newer dictionary" }
        val replacements = env.replacements.mapNotNull { e ->
            val spoken = e.spoken.trim()
            val written = e.written.trim()
            if (spoken.isEmpty() || written.isEmpty()) return@mapNotNull null
            DictionaryReplacement(
                spoken = spoken,
                written = written,
                inflects = e.inflects ?: true,
                noAcousticBoost = e.noAcousticBoost ?: false,
                allowsPhoneticMatching = e.allowsPhoneticMatching ?: true,
            )
        }
        val snippets = (env.snippets ?: emptyList()).mapNotNull { s ->
            val trigger = s.trigger.trim()
            if (trigger.isEmpty() || s.expansion.isEmpty()) return@mapNotNull null
            VoiceSnippet(trigger = trigger, expansion = s.expansion)
        }
        return DictionaryBundle(replacements = replacements, snippets = snippets)
    }

    fun merge(existing: DictionaryBundle, imported: DictionaryBundle): DictionaryMergeResult {
        val words = existing.replacements.toMutableList()
        val wordIndex = HashMap<String, Int>()
        words.forEachIndexed { i, r -> wordIndex[r.spoken.lowercase()] = i }

        var added = 0
        var updated = 0

        for (incoming in imported.replacements) {
            val key = incoming.spoken.lowercase()
            val idx = wordIndex[key]
            if (idx != null) {
                val cur = words[idx]
                val next = cur.copy(
                    spoken = incoming.spoken,
                    written = incoming.written,
                    inflects = incoming.inflects,
                    noAcousticBoost = incoming.noAcousticBoost,
                    allowsPhoneticMatching = incoming.allowsPhoneticMatching,
                )
                if (next != cur) {
                    words[idx] = next
                    updated++
                }
            } else {
                words.add(incoming)
                wordIndex[key] = words.lastIndex
                added++
            }
        }

        val snips = existing.snippets.toMutableList()
        val snipIndex = HashMap<String, Int>()
        snips.forEachIndexed { i, s -> snipIndex[s.trigger.lowercase()] = i }

        for (incoming in imported.snippets) {
            val key = incoming.trigger.lowercase()
            val idx = snipIndex[key]
            if (idx != null) {
                val cur = snips[idx]
                val next = cur.copy(trigger = incoming.trigger, expansion = incoming.expansion)
                if (next != cur) {
                    snips[idx] = next
                    updated++
                }
            } else {
                snips.add(incoming)
                snipIndex[key] = snips.lastIndex
                added++
            }
        }

        return DictionaryMergeResult(words, snips, added, updated)
    }
}

/** [reader] reads the file, away from the thread that draws. Whoever needs the words before that reads them first. */
class WordBook(
    private val file: File,
    reader: Executor = Executor { it.run() },
    private val onChange: ((List<DictionaryReplacement>, List<VoiceSnippet>) -> Unit)? = null,
) {
    private val _entries = MutableStateFlow<List<DictionaryReplacement>>(emptyList())
    val entries: StateFlow<List<DictionaryReplacement>> = _entries.asStateFlow()

    private val _snippets = MutableStateFlow<List<VoiceSnippet>>(emptyList())
    val snippets: StateFlow<List<VoiceSnippet>> = _snippets.asStateFlow()

    /** Whether there is a file that could not be read, which is not the same as no words. */
    var isUnreadable = false
        private set

    private val _unsaved = MutableStateFlow(false)

    /** The newest words are not on the disk, most likely because the disk is full. The next change tries again. */
    val unsaved: StateFlow<Boolean> = _unsaved.asStateFlow()

    private var loaded = false

    init {
        reader.execute(::load)
    }

    @Synchronized
    fun add(spoken: String, written: String): Boolean {
        val cleanWritten = written.trim()
        val cleanSpoken = spoken.trim().ifEmpty { cleanWritten }
        if (cleanWritten.isEmpty()) return false
        load()
        val merged = DictionaryTransfer.merge(
            DictionaryBundle(_entries.value, _snippets.value),
            DictionaryBundle(listOf(DictionaryReplacement(spoken = cleanSpoken, written = cleanWritten))),
        )
        if (merged.added + merged.updated == 0) return false
        commit(merged.replacements, merged.snippets)
        return true
    }

    @Synchronized
    fun removeWord(id: String) {
        load()
        val next = _entries.value.filterNot { it.id == id }
        if (next.size != _entries.value.size) commit(next, _snippets.value)
    }

    @Synchronized
    fun addSnippet(trigger: String, expansion: String): Boolean {
        val cleanTrigger = trigger.trim()
        if (cleanTrigger.isEmpty() || expansion.isEmpty()) return false
        load()
        val merged = DictionaryTransfer.merge(
            DictionaryBundle(_entries.value, _snippets.value),
            DictionaryBundle(emptyList(), listOf(VoiceSnippet(trigger = cleanTrigger, expansion = expansion))),
        )
        if (merged.added + merged.updated == 0) return false
        commit(merged.replacements, merged.snippets)
        return true
    }

    @Synchronized
    fun removeSnippet(id: String) {
        load()
        val next = _snippets.value.filterNot { it.id == id }
        if (next.size != _snippets.value.size) commit(_entries.value, next)
    }

    /**
     * Shows [with] what is in the book, and lets it write something else, while
     * nobody else can. Words that found no room on the disk are written first,
     * if there is room now.
     */
    @Synchronized
    fun <T> exchange(
        with: (
            words: List<DictionaryReplacement>,
            snippets: List<VoiceSnippet>,
            write: (List<DictionaryReplacement>, List<VoiceSnippet>) -> Unit,
        ) -> T,
    ): T {
        load()
        if (_unsaved.value) save()
        return with(_entries.value, _snippets.value, ::commit)
    }

    fun acousticVocabulary(): List<String> {
        load()
        return _entries.value.filterNot { it.noAcousticBoost }.map { it.written }.distinct()
    }

    /** Reads the file once. Whoever comes second waits until the first is done. */
    @Synchronized
    fun load() {
        if (loaded) return
        loaded = true
        if (!file.exists()) return
        runCatching {
            val bundle = DictionaryTransfer.readBundle(file.readText())
            _entries.value = bundle.replacements
            _snippets.value = bundle.snippets
        }.onFailure { isUnreadable = true }
    }

    private fun commit(words: List<DictionaryReplacement>, snips: List<VoiceSnippet>) {
        _entries.value = words
        _snippets.value = snips
        save()
        isUnreadable = false
        onChange?.invoke(words, snips)
    }

    private fun save() {
        _unsaved.value = runCatching {
            file.parentFile?.mkdirs()
            val tmp = File(file.parentFile, "${file.name}.tmp")
            tmp.writeText(DictionaryTransfer.export(_entries.value, _snippets.value))
            check(tmp.renameTo(file)) { "the dictionary could not be put in place" }
        }.isFailure
    }
}
