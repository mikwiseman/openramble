package com.waiwai.openramble

import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.system.WavFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.UUID
import java.util.concurrent.Executor

/** The list is read beside the thread that draws, and what happens meanwhile costs no dictation. */
class LateListTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val later = ArrayDeque<Runnable>()
    private val dir: File get() = tmp.root

    private fun late() = TakeStore(dir, reader = Executor { later += it })
    private fun take(text: String, id: String = UUID.randomUUID().toString()) =
        Take(id = id, state = TakeState.WRITTEN, text = text)

    private fun readNow() {
        while (later.isNotEmpty()) later.removeFirst().run()
    }

    private fun texts(store: TakeStore) = store.takes.value.map { it.text }.toSet()

    @Before
    fun saidBefore() = TakeStore(dir).add(take("said before"))

    @Test
    fun nothingIsShownBeforeTheListIsThereAndInOrder() {
        val store = late()
        store.open { store.add(take("found again")) }
        assertFalse(store.ready.value)
        assertTrue(store.takes.value.isEmpty())
        readNow()
        assertTrue(store.ready.value)
        assertEquals(setOf("said before", "found again"), texts(store))
    }

    @Test
    fun aDictationWrittenBeforeTheListIsReadJoinsIt() {
        val store = late()
        store.add(take("said at once"))
        assertEquals(setOf("said before", "said at once"), texts(store))
        readNow()
        assertEquals(setOf("said before", "said at once"), texts(store))
        assertEquals(setOf("said before", "said at once"), texts(TakeStore(dir)))
    }

    @Test
    fun aRecordingThatRunsAlreadyIsNoLeftover() {
        val leftover = File(dir, "${UUID.randomUUID()}.wav")
        val discarded = File(dir, "temp-${UUID.randomUUID()}.wav")
        for (file in listOf(leftover, discarded)) WavFile.writePcm16(file, ShortArray(WavFile.SAMPLE_RATE))
        val store = late()
        store.open { store.recoverUnlisted() }
        val running = store.newAudioFile(UUID.randomUUID().toString())
        WavFile.writePcm16(running, ShortArray(WavFile.SAMPLE_RATE))
        val imported = store.newTemporaryAudioFile(UUID.randomUUID().toString())
        WavFile.writePcm16(imported, ShortArray(WavFile.SAMPLE_RATE))
        readNow()
        assertTrue(running.exists())
        assertTrue(imported.exists())
        assertFalse(discarded.exists())
        assertEquals(setOf("said before", ""), texts(store))
        assertEquals("only the leftover is found again", leftover.nameWithoutExtension, store.takes.value.single { it.text.isEmpty() }.id)
    }
}
