package com.waiwai.openramble.model

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File

/**
 * The winds of the dictations that were on the screen, measured away from the
 * thread that draws. They stay in memory only: nothing new is kept of a sound.
 */
object Winds {
    private data class Place(val takeId: String, val reeds: IntRange)
    private class Measured(val length: Long, val written: Long, val wind: List<Double>)

    /** The dictation that was on the screen longest ago comes first, and is the first to go. */
    private val measured = object : LinkedHashMap<Place, Measured>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: Map.Entry<Place, Measured>) = size > MOST
    }

    /** A list that is scrolled fast does not take all threads that read files. */
    private val readers = Dispatchers.IO.limitedParallelism(2)

    /** What is known of a dictation without a look at its file. */
    fun known(takeId: String, reeds: IntRange = ORDINARY): List<Double>? =
        synchronized(measured) { measured[Place(takeId, reeds)]?.wind }

    /**
     * The wind of a dictation, empty when it has no sound that can be read. The file is measured again
     * only when it is another one: a dictation that was continued has a longer sound.
     */
    suspend fun of(takeId: String, reeds: IntRange = ORDINARY, sound: () -> File?): List<Double> = withContext(readers) {
        val file = sound() ?: return@withContext emptyList()
        val place = Place(takeId, reeds)
        val length = file.length()
        val written = file.lastModified()
        val before = synchronized(measured) { measured[place] }
        if (before != null && before.length == length && before.written == written) return@withContext before.wind
        val wind = windOf(file, reeds) { ensureActive() }
        synchronized(measured) { measured[place] = Measured(length, written, wind) }
        wind
    }

    private val ORDINARY = Line.SHORT..Line.LONG
    private const val MOST = 200
}
