package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.lang.ref.SoftReference

/** A take that was found, its words around the match, and where in them the found words are. */
@Serializable
data class SearchHit(val id: String, val snippet: String, val matches: List<List<Int>> = emptyList())

/** What holds every word asked for, newest first, and apart from it what only resembles it. */
@Serializable
data class SearchFound(
    val exact: List<SearchHit> = emptyList(),
    val related: List<SearchHit> = emptyList(),
)

/** One search over everything that was said, by the rules of `core/ramble-recall`. */
object Search {
    private val json = Json { ignoreUnknownKeys = true }

    @Serializable
    private data class Document(
        val id: String,
        val text: String,
        @SerialName("created_at_ms") val createdAtMs: Long,
    )

    /** Everything that can be found, written down once for all the letters of a question and not once for each. */
    private class Library(val takes: List<Take>, val documents: String?)

    /** Let go when the phone needs the room. */
    @Volatile
    private var library = SoftReference<Library>(null)

    private fun libraryOf(takes: List<Take>): Library = library.get()?.takeIf { it.takes === takes } ?: run {
        val documents = takes
            .filter { it.hasWords && !it.voiceLockSuppressed }
            .map { Document(id = it.id, text = it.text, createdAtMs = it.createdAtMs) }
        Library(takes, documents.takeIf { it.isNotEmpty() }?.let(json::encodeToString)).also { library = SoftReference(it) }
    }

    /** Words of another voice are covered in History, so a search does not give them away. */
    fun find(
        takes: List<Take>,
        query: String,
        search: (documents: String, query: String) -> String = NativeBridge::findJson,
    ): SearchFound {
        if (query.isBlank()) return SearchFound()
        val documents = libraryOf(takes).documents ?: return SearchFound()
        return json.decodeFromString(search(documents, query))
    }
}
