package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.model.DictationController.StreamedResult
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class StreamedResultTest {
    @Test
    fun blankRetryPreservesCommittedWordsButRespectsVoiceLock() = runTest {
        val stream = StreamedResult(
            listOf("first", "last"),
            listOf(listOf(NativeTimedWord("first", 0, 100)), listOf(NativeTimedWord("last", 100, 400))),
            listOf(128000, 144000),
            listOf(false, false),
            failed = false,
        )
        for (locked in listOf(false, true)) {
            val text = StringBuilder()
            val words = mutableListOf<NativeTimedWord>()
            val conditioned = stream.appendTo(288000, 1, 128000, text, words) { locked }
            assertEquals(if (locked) "first" else "first last", text.toString())
            assertEquals(if (locked) 0L else 8100L, words.last().t0Ms)
            assertFalse(conditioned)
        }
    }

    @Test
    fun successfulRetryReplacesThePreviousPieceOnce() = runTest {
        val stream = StreamedResult(
            listOf("earlier"), listOf(emptyList()), listOf(128000), listOf(false), failed = false,
        )
        val text = StringBuilder()
        val words = mutableListOf<NativeTimedWord>()
        stream.appendTo(144000, 0, 0, text, words) {
            text.append("earlier and later")
            words.add(NativeTimedWord("earlier", 50, 400))
            false
        }
        assertEquals("earlier and later", text.toString())
        assertEquals(50L, words.single().t0Ms)
    }
}
