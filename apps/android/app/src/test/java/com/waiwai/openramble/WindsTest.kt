package com.waiwai.openramble

import com.waiwai.openramble.model.Winds
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** A row of History asks for the wind of its dictation each time it comes onto the screen. */
class WindsTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private fun File.says(seconds: Int, loud: Int) = also { file ->
        WavFile.writePcm16(file, ShortArray(seconds * WavFile.SAMPLE_RATE) { (if (it / 4000 % 2 == 0) it * 37 % 201 * loud else 0).toShort() })
    }

    @Test
    fun aSoundIsMeasuredOnceAndAgainWhenTheDictationGoesOn() = runBlocking {
        val sound = tmp.newFile("1.wav").says(seconds = 5, loud = 20)
        assertNull("nothing is known before", Winds.known("goes-on"))
        val first = Winds.of("goes-on") { sound }
        assertEquals(36, first.size)
        assertSame("a row that comes back has its line at once", first, Winds.known("goes-on"))
        assertSame(first, Winds.of("goes-on") { sound })

        val longer = tmp.newFile("1-2.wav").says(seconds = 10, loud = 20)
        val second = Winds.of("goes-on") { longer }
        assertEquals(51, second.size)
        assertSame(second, Winds.known("goes-on"))
    }

    @Test
    fun aSoundOfTheSameLengthIsStillAnotherOne() = runBlocking {
        val sound = tmp.newFile().says(seconds = 2, loud = 20)
        val first = Winds.of("again") { sound }
        sound.says(seconds = 2, loud = 90).setLastModified(sound.lastModified() + 5_000)
        assertNotEquals(first, Winds.of("again") { sound })
    }

    @Test
    fun aPageWithRoomForMoreReedsDoesNotTakeTheLineOfTheRowAway() = runBlocking {
        val sound = tmp.newFile().says(seconds = 1, loud = 20)
        assertEquals(16, Winds.of("wide") { sound }.size)
        assertEquals(70, Winds.of("wide", reeds = 70..120) { sound }.size)
        assertEquals(16, Winds.known("wide")?.size)
        assertEquals(70, Winds.known("wide", reeds = 70..120)?.size)
    }

    @Test
    fun aDictationWithoutSoundHasNoWindAndOldOnesAreForgotten() = runBlocking {
        assertTrue(Winds.of("silent") { null }.isEmpty())
        val sound = tmp.newFile().says(seconds = 1, loud = 20)
        repeat(201) { Winds.of("many-$it") { sound } }
        assertNull(Winds.known("many-0"))
        assertEquals(16, Winds.known("many-200")?.size)
    }
}
