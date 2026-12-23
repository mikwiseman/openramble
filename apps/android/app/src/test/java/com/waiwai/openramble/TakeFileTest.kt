package com.waiwai.openramble

import com.waiwai.openramble.model.MomentFlag
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeFile
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.TimedWord
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.Executor

/** The list of dictations is the same file as before, and a change costs what changed, not all of History. */
class TakeFileTest {
    @get:Rule
    val tmp = TemporaryFolder()

    /** What wrote the file until now. */
    private val plain = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }
    private val spread = Json { encodeDefaults = true; prettyPrint = true }

    private val file by lazy { File(tmp.root, "takes.json") }

    private fun take(id: Int, text: String, vararg words: String) = Take(
        id = "$id",
        createdAtMs = 1_000L - id,
        text = text,
        words = words.mapIndexed { at, word -> TimedWord(word, at * 0.5, at * 0.5 + 0.4) },
        state = TakeState.WRITTEN,
    )

    private val takes = listOf(
        take(1, "Plain words.", "Plain", "words."),
        take(2, "A \"quoted\" } ] , { [ and \\ a slash\n\nand \"words\":[1]", "\"quoted\"", "}", "]\\", "\\\""),
        take(3, "Не только латиница, שלום, 👍🏽 and \u2028.", "שלום", "👍🏽"),
        take(4, "No times."),
        take(5, "", "words").copy(flags = listOf(MomentFlag(id = "words", offsetMs = 5L, label = "a, b]", createdAtMs = 1L))),
    )

    @Test
    fun theFileIsTheOneThatWasWrittenBefore() {
        TakeFile(file).write(takes)
        assertEquals(plain.encodeToString(takes), file.readText())
        TakeFile(file).write(emptyList())
        assertEquals("[]", file.readText())
        assertEquals(emptyList<Take>(), TakeFile(file).read())
    }

    @Test
    fun everyTakeIsReadAsItWas() {
        file.writeText(plain.encodeToString(takes))
        assertEquals(takes, TakeFile(file).read())
        // From an app that knew more, or wrote it in another way.
        file.writeText(plain.encodeToString(takes).replace("\"unseen\":false", "\"later\":{\"words\":[[]]},\"unseen\":false"))
        assertEquals(takes, TakeFile(file).read())
        file.writeText(spread.encodeToString(takes))
        assertEquals(takes, TakeFile(file).read())
        file.writeText("""[{"id":"old","createdAtMs":5,"text":"without the rest","state":"WRITTEN"}]""")
        assertEquals("without the rest", TakeFile(file).read().single().text)
    }

    @Test
    fun aChangeCostsWhatChanged() {
        file.writeText(plain.encodeToString(takes))
        val encoded = mutableListOf<String>()
        val list = TakeFile(file) { encoded += it.id; plain.encodeToString(it).encodeToByteArray() }
        val read = list.read()
        assertTrue("nobody asked when the words were spoken", read.none { (it.words as? TakeFile.SpokenWords)?.isRead == true })

        val changed = listOf(take(0, "New.", "New.")) + read.map { if (it.id == "2") it.copy(text = "Corrected.") else it }
        list.write(changed)
        assertEquals(listOf("0", "2"), encoded)
        assertEquals(plain.encodeToString(changed), file.readText())
        list.write(changed.drop(1))
        assertEquals("they are known now", 2, encoded.size)
        assertEquals(changed.drop(1), TakeFile(file).read())
    }

    @Test
    fun manyAreDeletedInOneGo() {
        val dir = tmp.newFolder("takes")
        TakeStore(dir).let { store -> takes.forEach { store.add(it.copy(audioFileName = "${it.id}.wav")) } }
        takes.forEach { File(dir, "${it.id}.wav").writeText("sound") }
        val asked = ArrayDeque<Runnable>()
        val store = TakeStore(dir, Executor { asked += it })
        store.delete(setOf("1", "3", "4", "not there"))
        assertEquals(listOf("2", "5"), store.takes.value.map { it.id })
        assertEquals("one list and three sounds", 4, asked.size)
        assertTrue("the sound goes after the list", File(dir, "1.wav").exists())
        asked.forEach { it.run() }
        assertEquals(setOf("takes.json", "2.wav", "5.wav"), dir.list()!!.toSet())
        assertEquals(listOf("2", "5"), TakeStore(dir).takes.value.map { it.id })
        store.delete(setOf("not there"))
        assertEquals("nothing changed", 4, asked.size)
        assertFalse(store.unsaved.value)
    }
}
