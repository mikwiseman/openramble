package com.waiwai.openramble

import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.MomentFlag
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.TimedWord
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.UUID

/** A dictation is deleted at once, and for a moment everything of it can come back. */
@OptIn(ExperimentalCoroutinesApi::class)
class DeleteUndoTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val dir: File
        get() = File(tmp.root, "files/takes").apply { mkdirs() }

    private fun take(text: String, minutesAgo: Long, state: TakeState = TakeState.WRITTEN): Take {
        val id = UUID.randomUUID().toString()
        WavFile.writePcm16(File(dir, "$id.wav"), ShortArray(WavFile.SAMPLE_RATE) { 500 })
        return Take(
            id = id,
            createdAtMs = 1_000_000L - minutesAgo * 60_000L,
            durationSec = 1.0,
            audioFileName = "$id.wav",
            text = text,
            words = listOf(TimedWord(text, 0.0, 1.0)),
            flags = listOf(MomentFlag(id = "f", offsetMs = 500L, createdAtMs = 1L)),
            state = state,
        )
    }

    private fun TestScope.controller(store: TakeStore): DictationController {
        val context = FakeTestContext(tmp.root)
        return DictationController(
            context, backgroundScope, store, WordBook(File(tmp.root, "words.json")), AppSettings(context), SpeechEngine(),
        )
    }

    @Test
    fun undoBringsBackTheWordsTheSoundAndThePlace() = runTest {
        val store = TakeStore(dir)
        val all = listOf(take("newest", 0), take("middle", 1), take("oldest", 2)).onEach(store::add)
        val dictation = controller(store)
        val sound = store.audioFileFor(all[1])!!.readBytes()

        dictation.deleteTake(all[1].id)
        assertEquals(listOf("newest", "oldest"), store.takes.value.map { it.text })
        assertEquals(listOf("newest", "oldest"), TakeStore(File(tmp.root, "copy").also { dir.copyRecursively(it) }).takes.value.map { it.text })
        assertEquals(Notice.DeleteUndo, dictation.ui.value.notice)

        dictation.undoDelete()
        advanceUntilIdle()
        assertEquals(all, store.takes.value)
        assertTrue(sound.contentEquals(store.audioFileFor(all[1])!!.readBytes()))
        assertEquals(all, TakeStore(dir).takes.value)
        assertNull(dictation.ui.value.notice)
    }

    @Test
    fun afterAMomentNothingIsLeftOfIt() = runTest {
        val store = TakeStore(dir)
        val gone = take("private", 0).also(store::add)
        val dictation = controller(store)
        dictation.deleteTake(gone.id)
        advanceTimeBy(5_001)
        runCurrent()
        assertEquals(listOf("takes.json"), dir.list()!!.toList())
        dictation.undoDelete()
        assertTrue(store.takes.value.isEmpty())
    }

    @Test
    fun anAppThatEndsMeanwhileKeepsItDeleted() = runTest {
        val store = TakeStore(dir)
        val gone = take("private", 0).also(store::add)
        controller(store).deleteTake(gone.id)

        val next = TakeStore(dir)
        controller(next)
        assertTrue(next.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), dir.list()!!.toList())
    }

    @Test
    fun wordsThatWereStillBeingWrittenArriveInWhatComesBack() {
        val store = TakeStore(dir)
        val busy = take("", 0, TakeState.WRITING).also(store::add)
        store.remove(busy.id)
        assertNull("it is in no list", store.take(busy.id))
        assertTrue("its sound is still read", store.audioFileFor(store.takeOrRemoved(busy.id)!!)!!.exists())
        store.update(busy.id) { it.copy(state = TakeState.WRITTEN, text = "ready now") }
        assertTrue(store.takes.value.isEmpty())
        store.putBack()
        assertEquals("ready now", store.takes.value.single().text)
        assertEquals("its sound is where it was", 16_000, WavFile.readAsFloats(store.audioFileFor(store.takes.value.single())!!).size)
        assertEquals(setOf("takes.json", busy.audioFileName), dir.list()!!.toSet())
    }

    @Test
    fun whatIsDeletedWhileItIsWrittenDoesNotComeBackWhenTheAppEnds() = runTest {
        val store = TakeStore(dir)
        val busy = take("", 0, TakeState.WRITING).also(store::add)
        controller(store).deleteTake(busy.id)

        val next = TakeStore(dir)
        controller(next)
        assertTrue(next.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), dir.list()!!.toList())
    }

    @Test
    fun onlyTheLastOneCanComeBack() {
        val store = TakeStore(dir)
        val first = take("first", 0).also(store::add)
        val second = take("second", 1).also(store::add)
        store.remove(first.id)
        store.remove(second.id)
        assertFalse(File(dir, "temp-${first.audioFileName}").exists())
        store.putBack()
        assertEquals(listOf("second"), store.takes.value.map { it.text })
    }
}
