package com.waiwai.openramble.model

import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.util.IdentityHashMap

/**
 * `takes.json`, which grows with History, and most of it is when each word was spoken. So those times are read
 * when somebody asks for them, and a take that did not change is written as the bytes it already has. What stands
 * in the file is what the plain serializer writes.
 */
internal class TakeFile(
    private val file: File,
    private val encode: (Take) -> ByteArray = { json.encodeToString(it).encodeToByteArray() },
) {
    /** Where a take is in the bytes that were read or written last. */
    private class Place(val bytes: ByteArray, val from: Int, val to: Int)

    private var places = IdentityHashMap<Take, Place>()

    @Synchronized
    fun read(): List<Take> {
        val bytes = file.readBytes()
        // A list that this app did not write is read as a whole.
        val found = runCatching { TakePlaces(bytes).all() }.getOrNull() ?: return json.decodeFromString(bytes.decodeToString())
        val withoutWords = buildString(found.sumOf { it.to - it.from - (it.wordsTo - it.wordsFrom) + 1 } + 2) {
            found.forEachIndexed { index, place ->
                append(if (index == 0) '[' else ',')
                append(bytes.decodeToString(place.from, place.wordsFrom)).append(NONE)
                append(bytes.decodeToString(place.wordsTo, place.to))
            }
            append(if (found.isEmpty()) NONE else "]")
        }
        return json.decodeFromString<List<Take>>(withoutWords).mapIndexed { index, read ->
            val place = found[index]
            val take = if (place.wordsTo - place.wordsFrom <= NONE.length) read else read.copy(words = SpokenWords(bytes, place.wordsFrom, place.wordsTo))
            take.also { places[it] = Place(bytes, place.from, place.to) }
        }
    }

    /** Puts [takes] in place of the old file in one step, or throws and leaves that whole. */
    @Synchronized
    fun write(takes: List<Take>) {
        val next = IdentityHashMap<Take, Place>(takes.size * 2)
        for (take in takes) next[take] = places[take] ?: encode(take).let { Place(it, 0, it.size) }
        places = next
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        tmp.outputStream().buffered(1 shl 16).use { out ->
            out.write('['.code)
            takes.forEachIndexed { index, take ->
                if (index > 0) out.write(','.code)
                next.getValue(take).let { out.write(it.bytes, it.from, it.to - it.from) }
            }
            out.write(']'.code)
        }
        check(tmp.renameTo(file)) { "the list could not be put in place" }
    }

    /** When each word was spoken, still as it stands in the file until somebody looks. */
    internal class SpokenWords(bytes: ByteArray, from: Int, to: Int) : AbstractList<TimedWord>(), RandomAccess {
        private val read = lazy {
            runCatching { json.decodeFromString<List<TimedWord>>(bytes.decodeToString(from, to)) }.getOrDefault(emptyList())
        }
        val isRead: Boolean get() = read.isInitialized()
        override val size: Int get() = read.value.size
        override fun get(index: Int): TimedWord = read.value[index]
    }

    companion object {
        private const val NONE = "[]"
        val json = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
        }
    }
}

/** Finds where every take of a list begins and ends, and its words, without reading what they say. */
private class TakePlaces(private val bytes: ByteArray) {
    class Found(val from: Int, val wordsFrom: Int, val wordsTo: Int, val to: Int)

    private var at = 0

    fun all(): List<Found> = buildList {
        expect('[')
        if (!skips(']')) {
            do add(take()) while (skips(','))
            expect(']')
        }
        check(at == bytes.size)
    }

    private fun take(): Found {
        val from = at
        var wordsFrom = -1
        var wordsTo = -1
        expect('{')
        do {
            val name = at
            skipText()
            val isWords = at - name == WORDS.size && WORDS.indices.all { bytes[name + it] == WORDS[it] }
            expect(':')
            if (isWords) {
                check(wordsFrom < 0 && bytes[at] == '['.code.toByte())
                wordsFrom = at
            }
            skipValue()
            if (isWords) wordsTo = at
        } while (skips(','))
        expect('}')
        check(wordsFrom >= 0)
        return Found(from, wordsFrom, wordsTo, at)
    }

    /** Up to the comma or the bracket that ends it. */
    private fun skipValue() {
        var depth = 0
        while (true) {
            when (bytes[at].toInt().toChar()) {
                '"' -> {
                    skipText()
                    continue
                }
                '[', '{' -> depth++
                ']', '}' -> if (depth-- == 0) return
                ',' -> if (depth == 0) return
            }
            at++
        }
    }

    private fun skipText() {
        expect('"')
        while (bytes[at] != QUOTE) at += if (bytes[at] == ESCAPE) 2 else 1
        at++
    }

    private fun skips(sign: Char): Boolean = (bytes[at] == sign.code.toByte()).also { if (it) at++ }

    private fun expect(sign: Char) = check(skips(sign))

    private companion object {
        val WORDS = "\"words\"".encodeToByteArray()
        const val QUOTE = '"'.code.toByte()
        const val ESCAPE = '\\'.code.toByte()
    }
}
