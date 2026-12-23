package com.waiwai.openramble

import com.waiwai.openramble.model.Reading
import com.waiwai.openramble.model.ReedField
import com.waiwai.openramble.model.ReedShape
import com.waiwai.openramble.model.Search
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TimedWord
import com.waiwai.openramble.model.WordTimeline
import com.waiwai.openramble.model.shape
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** How much is done for a long History and a long take. Counts, because a clock says more about the computer. */
class LessWorkTest {
    private fun take(atMs: Long, text: String = "Buy oat milk") = Take(createdAtMs = atMs, text = text, state = TakeState.WRITTEN)

    @Test
    fun aQuestionWritesTheLibraryDownOnceForAllItsLetters() {
        val asked = mutableListOf<String>()
        val answer = { documents: String, _: String -> asked += documents; """{"exact":[],"related":[]}""" }
        val takes = List(50) { take(it.toLong(), "Take $it") }
        for (letters in listOf("t", "ta", "tak")) Search.find(takes, letters, answer)
        assertSame(asked[0], asked[1])
        assertSame(asked[0], asked[2])

        Search.find(takes.drop(1), "tak", answer)
        assertNotSame("another list is another library", asked[0], asked[3])
        assertTrue("Take 0" in asked[0] && "Take 0" !in asked[3])
    }

    @Test
    fun aTakeThatPlaysChangesWithItsWordsOnly() {
        val said = List(600) { TimedWord("word$it", it * 0.4, it * 0.4 + if (it % 10 == 9) 0.1 else 0.4) }
        val reading = Reading(take(0, said.joinToString(" ") { it.text }).copy(words = said))
        val timeline = reading.timeline!!
        // The player says where it is 25 times a second.
        val steps = List(600 * 10) { timeline.at(it * 0.04) }
        val changes = steps.zipWithNext().count { (one, next) -> one != next }
        assertTrue("$changes changes in ${steps.size} steps", changes <= said.size + said.size / 10)
        assertEquals(WordTimeline.Heard(spoken = 1, marked = 0), timeline.at(0.2))
        assertEquals("a pause marks nothing", WordTimeline.Heard(spoken = 10, marked = null), timeline.at(3.9))
        assertEquals(WordTimeline.Heard(spoken = 0, marked = null), timeline.at(-1.0))
    }

    @Test
    fun theReedsAreShapedWithoutANewObjectForEach() {
        val field = ReedField.plant(400.0, 480.0, ReedField.Size.STAGE, 7)
        repeat(300) { field.step(1.0 / 60, 0.6, ReedField.Phase.LISTENING) }
        val shape = ReedShape()
        fun picture() = field.reeds.count { field.shape(it, shape) != null }
        assertEquals("all of them stand", field.reeds.size, picture())
        val before = allocated()
        repeat(100) { picture() }
        val bytes = allocated() - before
        assertTrue("$bytes bytes for ${field.reeds.size * 100} reeds", bytes < field.reeds.size * 100)
    }

    /** What this thread has asked the memory for. The phone's own classes do not know it, so it is looked up by name. */
    private fun allocated(): Long {
        val threads = Class.forName("java.lang.management.ManagementFactory").getMethod("getThreadMXBean").invoke(null)
        return Class.forName("com.sun.management.ThreadMXBean").getMethod("getCurrentThreadAllocatedBytes").invoke(threads) as Long
    }
}
