package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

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

    /** Words of another voice are covered in History, so a search does not give them away. */
    fun find(
        takes: List<Take>,
        query: String,
        search: (documents: String, query: String) -> String = NativeBridge::findJson,
    ): SearchFound {
        val documents = takes
            .filter { it.hasWords && !it.voiceLockSuppressed }
            .map { Document(id = it.id, text = it.text, createdAtMs = it.createdAtMs) }
        if (query.isBlank() || documents.isEmpty()) return SearchFound()
        return json.decodeFromString(search(json.encodeToString(documents), query))
    }
}
