package com.waiwai.openramble.model

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Base64
import java.util.UUID
import java.util.zip.Deflater
import java.util.zip.Inflater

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
) {
    fun summary(): String = when {
        added == 0 && updated == 0 -> "Every entry in that file is already here."
        updated == 0 -> if (added == 1) "1 entry added." else "$added entries added."
        added == 0 -> if (updated == 1) "1 entry changed." else "$updated entries changed."
        else -> "$added added, $updated changed."
    }
}

/**
 * Exact `DictionaryTransfer` v1 JSON envelope compatible with OpenRamble on Mac and iPhone.
 */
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

    private val prettyJson = Json {
        prettyPrint = true
        encodeDefaults = false
        ignoreUnknownKeys = true
    }

    private val compactJson = Json {
        prettyPrint = false
        encodeDefaults = false
        ignoreUnknownKeys = true
    }

    fun export(
        replacements: List<DictionaryReplacement>,
        snippets: List<VoiceSnippet> = emptyList(),
        compact: Boolean = false,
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
        return (if (compact) compactJson else prettyJson).encodeToString(env)
    }

    fun readBundle(rawJson: String): DictionaryBundle {
        val env = try {
            prettyJson.decodeFromString<Envelope>(rawJson)
        } catch (e: Exception) {
            throw IllegalArgumentException("This file is not an OpenRamble dictionary.")
        }
        if (env.openRambleDictionary > CURRENT_VERSION) {
            throw IllegalArgumentException(
                "This dictionary file needs a newer version of OpenRamble (format ${env.openRambleDictionary}).",
            )
        }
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

/**
 * Zero-cloud `openramble://dictionary?v=1&z=...` link codec matching Mac and iPhone.
 */
object DictionarySyncLink {
    const val SCHEME = "openramble"
    const val HOST = "dictionary"
    const val CURRENT_VERSION = 1
    private const val MAX_DECODED_BYTES = 2 * 1024 * 1024

    fun isDictionaryUrl(uriString: String): Boolean {
        val uri = runCatching { URI(uriString) }.getOrNull() ?: return false
        return uri.scheme?.equals(SCHEME, ignoreCase = true) == true &&
            uri.host?.equals(HOST, ignoreCase = true) == true
    }

    fun encode(
        replacements: List<DictionaryReplacement>,
        snippets: List<VoiceSnippet> = emptyList(),
    ): String {
        val compact = DictionaryTransfer.export(replacements, snippets, compact = true)
            .toByteArray(Charsets.UTF_8)
        // Raw deflate (matches Apple NSData.compressed(using: .zlib) and Python zlib fallback).
        val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true)
        deflater.setInput(compact)
        deflater.finish()
        val out = ByteArrayOutputStream()
        val buf = ByteArray(4096)
        while (!deflater.finished()) {
            val n = deflater.deflate(buf)
            if (n <= 0) break
            out.write(buf, 0, n)
        }
        deflater.end()
        val z = Base64.getUrlEncoder().withoutPadding().encodeToString(out.toByteArray())
        return "$SCHEME://$HOST?v=$CURRENT_VERSION&z=${URLEncoder.encode(z, "UTF-8")}"
    }

    fun decode(uriString: String): DictionaryBundle {
        val uri = runCatching { URI(uriString.trim()) }.getOrNull()
            ?: throw IllegalArgumentException("This link is not an OpenRamble dictionary sync link.")
        if (!uri.scheme.equals(SCHEME, ignoreCase = true) || !uri.host.equals(HOST, ignoreCase = true)) {
            throw IllegalArgumentException("This link is not an OpenRamble dictionary sync link.")
        }
        val query = parseQuery(uri.rawQuery.orEmpty())
        query["v"]?.let { rawV ->
            val v = rawV.toIntOrNull()
                ?: throw IllegalArgumentException("The dictionary sync link couldn't be read.")
            if (v < 1) throw IllegalArgumentException("The dictionary sync link couldn't be read.")
            if (v > CURRENT_VERSION) {
                throw IllegalArgumentException("This dictionary link needs a newer version of OpenRamble (format $v).")
            }
        }
        val rawZ = query["z"]
        val rawJ = query["j"]
        val jsonBytes = when {
            !rawZ.isNullOrEmpty() -> decompress(base64UrlDecode(rawZ))
            !rawJ.isNullOrEmpty() -> {
                val decoded = base64UrlDecode(rawJ)
                if (decoded.size > MAX_DECODED_BYTES) {
                    throw IllegalArgumentException("The dictionary sync link is too large.")
                }
                decoded
            }
            else -> throw IllegalArgumentException("The dictionary sync link couldn't be read.")
        }
        return DictionaryTransfer.readBundle(jsonBytes.toString(Charsets.UTF_8))
    }

    private fun parseQuery(rawQuery: String): Map<String, String> {
        if (rawQuery.isBlank()) return emptyMap()
        val map = LinkedHashMap<String, String>()
        for (pair in rawQuery.split("&")) {
            val idx = pair.indexOf('=')
            if (idx <= 0) continue
            val k = URLDecoder.decode(pair.substring(0, idx), "UTF-8")
            val v = URLDecoder.decode(pair.substring(idx + 1), "UTF-8")
            map[k] = v
        }
        return map
    }

    private fun base64UrlDecode(value: String): ByteArray {
        val padded = when (value.length % 4) {
            0 -> value
            2 -> "$value=="
            3 -> "$value="
            else -> throw IllegalArgumentException("The dictionary sync link couldn't be read.")
        }
        return runCatching { Base64.getUrlDecoder().decode(padded) }
            .getOrElse { throw IllegalArgumentException("The dictionary sync link couldn't be read.") }
    }

    private fun decompress(bytes: ByteArray): ByteArray {
        // Try raw deflate first (Apple NSData.compressed(.zlib)), then RFC 1950 zlib (Python zlib).
        inflate(bytes, nowrap = true)?.let { return it }
        inflate(bytes, nowrap = false)?.let { return it }
        throw IllegalArgumentException("The dictionary sync link couldn't be read.")
    }

    private fun inflate(input: ByteArray, nowrap: Boolean): ByteArray? {
        val inflater = Inflater(nowrap)
        return try {
            inflater.setInput(input)
            val out = ByteArrayOutputStream()
            val buf = ByteArray(4096)
            var total = 0
            while (!inflater.finished()) {
                val n = inflater.inflate(buf)
                if (n == 0) {
                    if (inflater.needsInput() || inflater.needsDictionary()) break
                }
                total += n
                if (total > MAX_DECODED_BYTES) return null
                out.write(buf, 0, n)
            }
            out.toByteArray().takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        } finally {
            inflater.end()
        }
    }
}

class WordBook(
    private val file: File,
    private val onChange: ((List<DictionaryReplacement>, List<VoiceSnippet>) -> Unit)? = null,
) {
    private val _entries = MutableStateFlow<List<DictionaryReplacement>>(emptyList())
    val entries: StateFlow<List<DictionaryReplacement>> = _entries.asStateFlow()

    private val _snippets = MutableStateFlow<List<VoiceSnippet>>(emptyList())
    val snippets: StateFlow<List<VoiceSnippet>> = _snippets.asStateFlow()

    init {
        file.parentFile?.mkdirs()
        load()
    }

    @Synchronized
    fun add(spoken: String, written: String): Boolean {
        val cleanWritten = written.trim()
        val cleanSpoken = spoken.trim().ifEmpty { cleanWritten }
        if (cleanWritten.isEmpty()) return false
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
        val next = _entries.value.filterNot { it.id == id }
        if (next.size != _entries.value.size) commit(next, _snippets.value)
    }

    @Synchronized
    fun addSnippet(trigger: String, expansion: String): Boolean {
        val cleanTrigger = trigger.trim()
        if (cleanTrigger.isEmpty() || expansion.isEmpty()) return false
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
        val next = _snippets.value.filterNot { it.id == id }
        if (next.size != _snippets.value.size) commit(_entries.value, next)
    }

    @Synchronized
    fun mergeJson(rawJson: String): DictionaryMergeResult {
        val incoming = DictionaryTransfer.readBundle(rawJson)
        val merged = DictionaryTransfer.merge(DictionaryBundle(_entries.value, _snippets.value), incoming)
        if (merged.added + merged.updated > 0) {
            commit(merged.replacements, merged.snippets)
        }
        return merged
    }

    @Synchronized
    fun mergeSyncLink(url: String): DictionaryMergeResult {
        val incoming = DictionarySyncLink.decode(url)
        val merged = DictionaryTransfer.merge(DictionaryBundle(_entries.value, _snippets.value), incoming)
        if (merged.added + merged.updated > 0) {
            commit(merged.replacements, merged.snippets)
        }
        return merged
    }

    fun exportJson(): String = DictionaryTransfer.export(_entries.value, _snippets.value)

    fun exportSyncLink(): String = DictionarySyncLink.encode(_entries.value, _snippets.value)

    fun acousticVocabulary(): List<String> =
        _entries.value.filterNot { it.noAcousticBoost }.map { it.written }.distinct()

    private fun load() {
        if (!file.exists()) return
        runCatching {
            val bundle = DictionaryTransfer.readBundle(file.readText())
            _entries.value = bundle.replacements
            _snippets.value = bundle.snippets
        }
    }

    private fun commit(words: List<DictionaryReplacement>, snips: List<VoiceSnippet>) {
        _entries.value = words
        _snippets.value = snips
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(DictionaryTransfer.export(words, snips))
        if (!tmp.renameTo(file)) {
            file.writeText(tmp.readText())
            tmp.delete()
        }
        onChange?.invoke(words, snips)
    }
}
