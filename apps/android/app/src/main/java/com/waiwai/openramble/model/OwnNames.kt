package com.waiwai.openramble.model

/**
 * The names a person says, spelled as Ramble already wrote them: once "iPhone"
 * stood in two dictations, the next one no longer says "айфон". Worked out from
 * the dictations that are kept, again when they change, and never saved.
 */
internal class OwnNames(private val find: (List<String>) -> List<String>) {
    private var searched: List<Take>? = null
    private var names: List<String> = emptyList()

    /** [takes]: every dictation that is kept, newest first. */
    @Synchronized
    fun of(takes: List<Take>): List<String> {
        if (takes !== searched) {
            val texts = takes.filter { it.hasWords && !it.voiceLockSuppressed }.take(NEWEST).map { it.text }
            names = if (texts.size < 2) emptyList() else find(texts)
            searched = takes
        }
        return names
    }

    private companion object {
        /** As many as the search reads. */
        const val NEWEST = 1000
    }
}
