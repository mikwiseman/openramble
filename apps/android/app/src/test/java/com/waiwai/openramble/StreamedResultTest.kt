package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.model.StreamedResult
import com.waiwai.openramble.model.recoverPiece
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class StreamedResultTest {
    @Test
    fun aWhisperNeedsTheWholePreviousPiece() = runTest {
        val calls = mutableListOf<Int>()
        val result = recoverPiece(
            previous = "First part.", from = 0, cut = 228000, end = 291591,
            read = { a, b -> FloatArray(b - a) },
            hasSpeech = { _, after -> after == 32000 },
        ) { samples ->
            calls.add(samples.size)
            if (samples.size == 291591) {
                RecognizeResult("ok", "changed words last", listOf(
                    NativeTimedWord("changed", 1000, 1200),
                    NativeTimedWord("words", 1300, 1600),
                    NativeTimedWord("last", 14300, 14600),
                ))
            } else {
                RecognizeResult("ok")
            }
        }
        assertEquals(listOf(95591, 291591), calls)
        assertEquals("last", result?.text)
        assertEquals(50L, result?.words?.single()?.t0Ms)
    }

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
