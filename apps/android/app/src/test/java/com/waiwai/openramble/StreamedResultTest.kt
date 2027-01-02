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
                    NativeTimedWord("the", 14230, 14290),
                    NativeTimedWord("last", 14300, 14600),
                ))
            } else {
                RecognizeResult("ok")
            }
        }
        assertEquals(listOf(95591, 291591), calls)
        assertEquals("the last", result?.text)
        assertEquals(listOf(0L, 50L), result?.words?.map { it.t0Ms })
    }

    @Test
    fun theWordAtTheCutComesOnce() = runTest {
        for ((written, heard, added) in listOf(
            Triple("a wide yellow beard.", listOf("wide", "yellow", "band."), "band."),
            Triple("ideas about the rainbows.", listOf("the", "rainbow", "have"), "have"),
            Triple("I want to go", listOf("go", "to", "the"), "to the"),
        )) {
            val result = recoverPiece(
                previous = written, from = 0, cut = 80000, end = 112000,
                read = { a, b -> FloatArray(b - a) },
                hasSpeech = { _, _ -> true },
            ) { samples ->
                if (samples.size < 112000) RecognizeResult("ok") else {
                    RecognizeResult("ok", heard.joinToString(" "), heard.mapIndexed { i, word ->
                        NativeTimedWord(word, 4600L + 300 * i, 4900L + 300 * i)
                    })
                }
            }
            assertEquals(added, result?.text)
        }
    }

    @Test
    fun onlyBlankUnfilteredPiecesNeedTheDetector() = runTest {
        for (locked in listOf(false, true)) {
            val pieces = StreamedResult(
                listOf("First", "", "last"), List(3) { emptyList() }, listOf(100000, 70000, 80000),
                listOf(false, locked, false), failed = false,
            )
            val text = StringBuilder()
            pieces.appendTo(250000, 3, 250000, text, mutableListOf(), retry = { before, from, cut, end ->
                assertFalse(locked)
                assertEquals(listOf(0, 100000, 170000), listOf(from, cut, end))
                recoverPiece(before, from, cut, end, { a, b -> FloatArray(b - a) }, { _, _ -> true }) {
                    RecognizeResult("ok", if (it.size == end) "first middle" else "")
                }
            }) { error("no tail") }
            assertEquals(if (locked) "First last" else "First middle last", text.toString())
        }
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
