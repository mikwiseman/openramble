package com.waiwai.openramble

import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.CaptureEnd
import com.waiwai.openramble.system.WavFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean

/** A phone without free space loses no words, and does not end the app. */
class FullDiskTest {
    @get:Rule
    val tmp = TemporaryFolder()

    /** Nothing can be written to [file] until the returned directory is deleted. */
    private fun block(file: File): File = File(file.path + ".tmp").also {
        it.mkdirs()
        File(it, "in the way").writeText("x")
    }

    private fun take(id: String, text: String) = Take(id = id, state = TakeState.WRITTEN, text = text)

    @Test
    fun aTakeStaysOnTheScreenAndIsWrittenDownWhenThereIsRoom() {
        val dir = tmp.newFolder("takes")
        val store = TakeStore(dir)
        store.add(take("a", "said before"))
        val full = block(File(dir, "takes.json"))

        store.add(take("b", "said now"))
        assertEquals(setOf("a", "b"), store.takes.value.map { it.id }.toSet())
        assertTrue(store.unsaved.value)
        assertEquals("the old list is still whole", listOf("a"), TakeStore(dir).takes.value.map { it.id })

        full.deleteRecursively()
        store.update("a") { it.copy(text = "said before, and corrected") }
        assertFalse(store.unsaved.value)
        assertEquals(setOf("a", "b"), TakeStore(dir).takes.value.map { it.id }.toSet())
    }

    @Test
    fun theListIsWrittenAgainOnceSoundWasDeleted() {
        val dir = tmp.newFolder("takes")
        val later = ArrayDeque<Runnable>()
        val store = TakeStore(dir, Executor { later += it })
        val sound = File(dir, "a.wav").apply { writeText("sound") }
        store.add(take("a", "long").copy(audioFileName = "a.wav"))
        later.removeFirst().run()

        val full = block(File(dir, "takes.json"))
        store.delete("a")
        later.removeFirst().run()
        assertTrue(store.unsaved.value)
        assertTrue("the sound goes after the list", sound.exists())
        full.deleteRecursively()
        later.removeFirst().run()
        assertFalse(sound.exists())
        assertFalse(store.unsaved.value)
        assertTrue(TakeStore(dir).takes.value.isEmpty())
    }

    @Test
    fun severalChangesAreWrittenOnce() {
        val dir = tmp.newFolder("takes")
        val later = ArrayDeque<Runnable>()
        val store = TakeStore(dir, Executor { later += it })
        store.add(take("a", "1"))
        store.add(take("b", "2"))
        assertEquals(2, store.takes.value.size)
        later.removeFirst().run()
        assertEquals("the first writing holds them all", 2, TakeStore(dir).takes.value.size)
        val written = File(dir, "takes.json").lastModified()
        later.removeFirst().run()
        assertEquals(written, File(dir, "takes.json").lastModified())
    }

    @Test
    fun wordsAndNumbersOnlyWait() {
        val words = File(tmp.root, "words.json")
        val stats = File(tmp.root, "stats.json")
        val book = WordBook(words)
        val numbers = RambleStatsStore(stats)
        val full = listOf(block(words), block(stats))

        assertTrue(book.add("kubernetis", "Kubernetes"))
        assertTrue(book.unsaved.value)
        numbers.recordTake(words = 5, speakingSeconds = 2.0)
        assertEquals(5L, numbers.stats.value.totalWords)

        full.forEach { it.deleteRecursively() }
        book.add("ci", "CI")
        numbers.recordTake(words = 1, speakingSeconds = 1.0)
        assertFalse(book.unsaved.value)
        assertEquals(2, WordBook(words).entries.value.size)
        assertEquals(6L, RambleStatsStore(stats).stats.value.totalWords)
    }

    // ---- The recording itself ------------------------------------------------

    /** Half a second of sound in five reads, and then [then]. */
    private fun microphone(then: () -> Int): (ShortArray) -> Int {
        var reads = 0
        return { buffer ->
            if (reads++ < 5) {
                buffer.fill(1000)
                buffer.size
            } else {
                then()
            }
        }
    }

    @Test
    fun aRecordingTheMicrophoneLeavesIsWhole() {
        val file = tmp.newFile("a.wav")
        val end = AudioRecorder.capture(
            read = microphone { -6 }, // AudioRecord.ERROR_DEAD_OBJECT
            destination = file,
            previousBytes = 0L,
            running = { true },
            onSound = { _, _ -> },
        )
        assertEquals(CaptureEnd.MICROPHONE_STOPPED, end)
        assertEquals(8000, WavFile.readAsFloats(file).size)
    }

    @Test
    fun aMicrophoneThatOnlyAnswersWithNothingIsGone() {
        val end = AudioRecorder.capture(
            read = microphone { 0 },
            destination = tmp.newFile("a.wav"),
            previousBytes = 0L,
            running = { true },
            onSound = { _, _ -> },
            pause = {},
        )
        assertEquals(CaptureEnd.MICROPHONE_STOPPED, end)
    }

    /** Some phones hand out nothing at all during a call. */
    @Test
    fun aMicrophoneThatIsWithACallAndAnswersWithNothingIsNotGone() {
        val file = tmp.newFile("a.wav")
        var calls = 0
        val end = AudioRecorder.capture(
            read = microphone { if (calls < 500) 0 else -6 },
            destination = file,
            previousBytes = 0L,
            running = { true },
            onSound = { _, _ -> },
            isAway = { calls < 500 },
            pause = { calls++ },
        )
        assertEquals(500, calls)
        assertEquals(CaptureEnd.MICROPHONE_STOPPED, end)
        assertEquals(8000, WavFile.readAsFloats(file).size)
    }

    @Test
    fun aRecordingThatNoLongerFitsOnThePhoneIsKeptUpToThere() {
        val file = tmp.newFile("a.wav")
        val end = AudioRecorder.capture(
            read = microphone { throw IOException("No space left on device") },
            destination = file,
            previousBytes = 0L,
            running = { true },
            onSound = { _, _ -> },
        )
        assertEquals(CaptureEnd.NO_SPACE, end)
        assertEquals(8000, WavFile.readAsFloats(file).size)
    }

    @Test
    fun stoppingDuringAnEmptyOrErrorReadEndsAtOnce() {
        for (answer in listOf(0, -3)) {
            val file = tmp.newFile("stop-$answer.wav")
            var active = true
            var pauses = 0
            val end = AudioRecorder.capture(
                read = {
                    active = false
                    answer
                },
                destination = file,
                previousBytes = 0L,
                running = { active },
                onSound = { _, _ -> },
                pause = { pauses++ },
            )
            assertEquals(CaptureEnd.STOPPED, end)
            assertEquals(0, pauses)
        }
    }

    /**
     * A call: Android hands out silence, says so [late] reads after it began, and as late when it is over. The room is
     * counted from 1, a tenth of a second at a time, so the file tells which moments are in it.
     */
    private fun duringACall(from: Int, until: Int, late: Int): List<Int> {
        val file = tmp.newFile()
        var reads = 0
        val heard = mutableListOf<Float>()
        AudioRecorder.capture(
            read = { buffer ->
                reads++
                buffer.fill(if (reads in from..until) 0 else reads.toShort())
                buffer.size
            },
            destination = file,
            previousBytes = 0L,
            running = { reads < 100 },
            isAway = { reads in from + late..until + late },
            onSound = { samples, count -> repeat(count) { heard += samples[it] / 32768f } },
        )
        val written = WavFile.readAsFloats(file)
        assertEquals("the words of the moment and the file are of the same sound", heard, written.toList())
        return written.toList().chunked(1600) { (it.first() * 32768f).toInt() }
    }

    @Test
    fun onlyTheSilenceOfACallIsLeftOut() {
        for (late in 0..3) {
            val moments = duringACall(from = 31, until = 70, late)
            assertEquals("said $late late", (1..30) + (71..100), moments.filter { it != 0 })
            assertTrue("only what was said: $moments", moments.size in 60..60 + late)
        }
    }

    @Test
    fun aRecordingBegunDuringACallIsEmptyUntilItIsOver() =
        assertEquals((71..100).toList(), duringACall(from = 1, until = 70, late = 0))

    @Test
    fun aRecordingThatGoesOnKeepsItsBeginning() {
        val file = tmp.newFile("a.wav")
        for (previous in listOf(0L, 16_000L)) {
            var left = 5
            val end = AudioRecorder.capture(
                read = { it.size },
                destination = file,
                previousBytes = previous,
                running = { left-- > 0 },
                onSound = { _, _ -> },
            )
            assertEquals(CaptureEnd.STOPPED, end)
        }
        assertEquals(16_000, WavFile.readAsFloats(file).size)
    }

    @Test
    fun previewRingIsErasedWhenCaptureStopsAndPreservesNewerCapture() {
        val recorder = AudioRecorder()
        val ringField = AudioRecorder::class.java.getDeclaredField("previewRing").apply { isAccessible = true }
        val posField = AudioRecorder::class.java.getDeclaredField("ringWritePos").apply { isAccessible = true }
        val countField = AudioRecorder::class.java.getDeclaredField("ringCount").apply { isAccessible = true }
        val recordingField = AudioRecorder::class.java.getDeclaredField("recording").apply { isAccessible = true }
        val ring = ringField.get(recorder) as FloatArray

        fun fillPreview() {
            for (i in 0 until 160) ring[i] = 0.25f
            posField.setInt(recorder, 160)
            countField.setInt(recorder, 160)
        }

        fillPreview()
        assertEquals(160, recorder.recentSamples().size)

        recorder.stop()
        assertTrue("stopped recorder must not expose deleted audio", recorder.recentSamples().isEmpty())
        assertTrue("preview ring samples must be zeroed", ring.all { it == 0f })

        // An active capture must not be wiped by an idle clear.
        fillPreview()
        val recording = recordingField.get(recorder) as AtomicBoolean
        recording.set(true)
        recorder.clearPreviewIfIdle()
        assertEquals(160, recorder.recentSamples().size)

        recording.set(false)
        recorder.clearPreviewIfIdle()
        assertTrue(recorder.recentSamples().isEmpty())
        assertTrue(ring.all { it == 0f })
    }
}
