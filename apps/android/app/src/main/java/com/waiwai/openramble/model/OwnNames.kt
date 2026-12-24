package com.waiwai.openramble.model

/**
 * The names a person says, spelled as Ramble already wrote them: once "iPhone"
 * stood in two dictations, the next one no longer says "айфон". Worked out from
 * the dictations that are kept, and never saved.
 */
internal class OwnNames(private val find: (List<String>) -> List<String>) {
    private var searched: List<String> = emptyList()

    /** What the last [search] found. A dictation takes these and waits for no search. */
    @Volatile
    var known: List<String> = emptyList()
        private set

    /** Looks through [takes], every dictation that is kept, newest first. Asked again whenever they change. */
    fun search(takes: List<Take>) {
        val texts = takes.asSequence().filter { it.hasWords && !it.voiceLockSuppressed }.map { it.text }.take(NEWEST).toList()
        if (texts == searched) return
        known = if (texts.size < 2) emptyList() else find(texts)
        searched = texts
    }

    private companion object {
        /** As many as the search reads. */
        const val NEWEST = 1000
    }
}
