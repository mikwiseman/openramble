package com.waiwai.openramble

import com.waiwai.openramble.engine.Decision
import com.waiwai.openramble.engine.Pause
import com.waiwai.openramble.model.PhraseBuffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** What is being said, in phrases the engine can take. */
class PhraseBufferTest {
    private fun frame(vararg samples: Int) = FloatArray(samples.size) { samples[it].toFloat() }

    @Test
    fun aPhraseEndsWhereThePauseBeganAndTheRestWaits() {
        val peaks = mutableListOf<Float>()
        var cut: Int? = null
        val phrases = PhraseBuffer(longest = 8) { peak, _ -> peaks += peak; cut?.let { Decision(Pause.PHRASE_ENDS, it) } }
        assertNull(phrases.add(frame(1, -2, 3)))
        cut = 4
        assertArrayEquals(frame(1, -2, 3, 4), phrases.add(frame(4, 5, 6))!!.samples, 0f)
        cut = 2
        assertArrayEquals(frame(5, 6), phrases.add(frame(7))!!.samples, 0f)
        assertEquals("a quiet frame is as loud as its loudest sample", listOf(3f, 6f, 7f), peaks)
    }

    @Test
    fun whatMayBeTheEndStillWaitsForItsPhrase() {
        val decisions = ArrayDeque(listOf(Decision(Pause.MAY_BE_THE_END, 4), Decision(Pause.GOES_ON, 0), Decision(Pause.PHRASE_ENDS, 7)))
        val phrases = PhraseBuffer(longest = 8) { _, _ -> decisions.removeFirst() }
        val all = phrases.add(frame(1, 2, 3, 4, 5))!!
        assertEquals(Pause.MAY_BE_THE_END, all.pause)
        assertArrayEquals(frame(1, 2, 3, 4), all.samples, 0f)
        // The engine is handed a quiet voice raised, and that must not be raised again.
        all.samples.fill(9f)
        assertEquals(Pause.GOES_ON, phrases.add(frame(6))!!.pause)
        assertArrayEquals(frame(1, 2, 3, 4, 5, 6, 7), phrases.add(frame(7))!!.samples, 0f)
    }

    @Test
    fun aPhraseThatNeverEndsIsGivenUpAtTheLimit() {
        var asked = 0
        val phrases = PhraseBuffer(longest = 8) { _, _ -> asked++; null }
        repeat(4) { assertNull(phrases.add(frame(1, 1))) }
        assertFalse("as much as the engine takes", phrases.isGivenUp)
        assertNull(phrases.add(frame(1)))
        assertTrue(phrases.isGivenUp)
        assertNull(phrases.add(frame(1)))
        assertEquals("nothing is cut any more", 4, asked)
    }

    @Test
    fun thePausesMakeRoomAgain() {
        val phrases = PhraseBuffer(longest = 8) { _, count -> Decision(Pause.PHRASE_ENDS, count) }
        repeat(100) { assertEquals(4, phrases.add(frame(1, 2, 3, 4))?.samples?.size) }
        assertFalse(phrases.isGivenUp)
    }

    /** The engine refuses a longer piece, and then the words of the whole recording would be missing. */
    @Test
    fun theLimitIsTheOneOfTheEngine() {
        val engine = File("../../../engine/src/ore.c").readText()
        val seconds = Regex("""n_samples > (\d+) \* m->mel\.sample_rate""").find(engine)!!.groupValues[1].toInt()
        assertEquals(seconds * 16_000, PhraseBuffer.LONGEST)
    }
}
