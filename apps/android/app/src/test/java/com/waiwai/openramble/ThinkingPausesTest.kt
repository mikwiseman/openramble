package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeThinkingPauses
import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.model.listen
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import kotlin.math.sin

/** A pause to think in the middle of a sentence, through the real native library. */
class ThinkingPausesTest {
    @Before
    fun loadsTheLibraryOfThisComputer() = HostLibrary.load()

    private fun words(vararg all: Pair<String, Long>) = all.map { (text, at) -> NativeTimedWord(text, at, at + 300) }

    private fun speech(seconds: Int) = FloatArray(seconds * WavFile.SAMPLE_RATE) { 0.3f * sin(it * 0.16f) }

    private val sound = speech(2) + FloatArray(2 * WavFile.SAMPLE_RATE) + speech(2)
    private val brokenInTwo = words("Мы" to 100, "хотели." to 1_400, "Поехать" to 4_100, "туда." to 5_400)
    private val again = words("хотели" to 1_400, "поехать" to 2_600, "туда." to 3_900)

    @Test
    fun theStopGoesAndTheWordsStayWhereTheyWere() = runBlocking {
        NativeThinkingPauses().use { pauses ->
            pauses.hear(brokenInTwo, sound, base = 0, isKept = false)
            val lengths = mutableListOf<Int>()
            pauses.listen({ true }) {
                lengths += it.size
                RecognizeResult("ok", words = again)
            }
            assertEquals("with half a second of the pause", listOf(72_000), lengths)
            val (text, words) = pauses.settled("Мы хотели. Поехать туда.", brokenInTwo)!!
            assertEquals("Мы хотели поехать туда.", text)
            assertEquals(listOf("Мы", "хотели", "поехать", "туда."), words.map { it.text })
            assertEquals(brokenInTwo.map { it.t0Ms }, words.map { it.t0Ms })
        }
    }

    @Test
    fun whatIsCalledOffIsHeardLaterAndWhatFailsIsNot() = runBlocking {
        NativeThinkingPauses().use { pauses ->
            pauses.hear(brokenInTwo, sound, base = 0, isKept = false)
            var isOver = false
            pauses.listen({ !isOver }) {
                isOver = true
                RecognizeResult("aborted")
            }
            var asked = 0
            pauses.listen({ true }) {
                asked++
                RecognizeResult("error")
            }
            assertEquals(1, asked)
            assertNull(pauses.next())
            assertNull(pauses.settled("Мы хотели. Поехать туда.", brokenInTwo))
        }
    }

    @Test
    fun nothingIsHeardOnceItIsClosed() {
        val pauses = NativeThinkingPauses()
        pauses.hear(brokenInTwo, sound, base = 0, isKept = false)
        pauses.close()
        pauses.close()
        assertNull(pauses.next())
        pauses.heard(again)
        assertNull(pauses.settled("Мы хотели. Поехать туда.", brokenInTwo))
    }
}
