package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.FollowedVoice
import com.waiwai.openramble.model.GhostModeController
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.MomentFlag
import com.waiwai.openramble.model.OrdinaryWords
import com.waiwai.openramble.model.StageContent
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeFailure
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.TapWordFixer
import com.waiwai.openramble.model.TimedWord
import com.waiwai.openramble.model.VoiceLockKeepReason
import com.waiwai.openramble.model.VoiceLockWordFilterResult
import com.waiwai.openramble.model.VoicePart
import com.waiwai.openramble.model.WalkState
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.ImeMic
import com.waiwai.openramble.system.MemoryRoom
import com.waiwai.openramble.system.PcmBlocks
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.test.TestScope
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

/** Words and sound are neither lost in silence nor kept against the person's choice. */
class TakeSafetyTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val takesDir: File
        get() = File(tmp.root, "files/takes").apply { mkdirs() }

    /** A recording whose header was never completed, as Android leaves it when it ends the app. */
    private fun cutOff(name: String, seconds: Double = 2.0): File = File(takesDir, "$name.wav").also { file ->
        FileOutputStream(file).use { out ->
            WavFile.writeHeader(out, 0L)
            out.write(ByteArray((seconds * WavFile.SAMPLE_RATE).toInt() * 2) { 1 })
        }
    }

    private fun controller(
        store: TakeStore,
        context: FakeTestContext = FakeTestContext(tmp.root),
        ghost: GhostModeController = GhostModeController(),
    ) = DictationController(
        context = context,
        scope = TestScope(),
        store = store,
        wordBook = WordBook(File(tmp.root, "words.json")),
        settings = AppSettings(context),
        engine = SpeechEngine(),
        ghostMode = ghost,
    )

    // ---- A paused or interrupted recording ----------------------------------

    @Test
    fun aPausedRecordingIsInHistoryAfterAndroidEndsTheApp() {
        val id = UUID.randomUUID().toString()
        val audio = cutOff(id)
        val flag = MomentFlag(id = "f", offsetMs = 500L, createdAtMs = 1L)
        val store = TakeStore(takesDir)
        store.hold(Take(id = id, durationSec = 1.0, audioFileName = audio.name, flags = listOf(flag)))
        assertTrue("a paused recording is not a take yet", store.takes.value.isEmpty())
        store.add(Take(id = "other", state = TakeState.WRITTEN, text = "said on the keyboard meanwhile"))

        val found = TakeStore(takesDir).take(id)!!
        assertEquals(TakeState.FAILED, found.state)
        assertEquals(TakeFailure.INTERRUPTED, found.failure)
        assertEquals(listOf(flag), found.flags)
        // It had gone on after the pause, so the file is longer than what was written down.
        assertEquals(2.0, found.durationSec, 0.001)
        assertEquals(2 * WavFile.SAMPLE_RATE, WavFile.readAsFloats(audio).size)
    }

    @Test
    fun finishingOrDiscardingAPausedRecordingLeavesOneEntryOrNone() {
        val id = UUID.randomUUID().toString()
        val audio = cutOff(id)
        val held = Take(id = id, audioFileName = audio.name)
        val store = TakeStore(takesDir)
        store.hold(held)
        store.add(held.copy(state = TakeState.WRITTEN, text = "done"))
        assertEquals(listOf("done"), TakeStore(takesDir).takes.value.map { it.text })

        store.delete(id)
        store.hold(held)
        store.clearAll()
        assertEquals("a recording in progress is not cleared", listOf(id), TakeStore(takesDir).takes.value.map { it.id })
        store.release()
        assertTrue(TakeStore(takesDir).takes.value.isEmpty())
    }

    @Test
    fun soundWithoutAnEntryComesBackAtStart() {
        val id = UUID.randomUUID().toString()
        val listed = Take(id = UUID.randomUUID().toString(), state = TakeState.WRITTEN, text = "kept")
        TakeStore(takesDir).add(listed)
        cutOff(id)
        val tooShort = cutOff(UUID.randomUUID().toString(), seconds = 0.1)
        val leftoverOfAJoin = cutOff("${listed.id}-${UUID.randomUUID()}")

        val store = TakeStore(takesDir)
        controller(store)

        assertEquals(setOf(id, listed.id), store.takes.value.map { it.id }.toSet())
        assertEquals(TakeFailure.INTERRUPTED, store.take(id)?.failure)
        assertEquals(2.0, store.take(id)!!.durationSec, 0.001)
        assertFalse(tooShort.exists())
        assertFalse(leftoverOfAJoin.exists())
        assertEquals("the entry is written down", 2, TakeStore(takesDir).takes.value.size)
    }

    @Test
    fun soundWithoutAnEntryIsDeletedAtStartWhenNothingMayBeKept() {
        val never = FakeTestContext(tmp.root)
        AppSettings(never).setKeepDictations(KeepDictations.NEVER)
        var audio = cutOff(UUID.randomUUID().toString())
        var store = TakeStore(takesDir)
        controller(store, never)
        assertFalse(audio.exists())
        assertTrue(store.takes.value.isEmpty())

        audio = cutOff(UUID.randomUUID().toString())
        store = TakeStore(takesDir)
        controller(store, ghost = GhostModeController(initialEnabled = true))
        assertFalse(audio.exists())
        assertTrue(store.takes.value.isEmpty())
    }

    @Test
    fun aListThatCannotBeReadDeletesNoSound() {
        val audio = cutOff(UUID.randomUUID().toString())
        File(takesDir, "takes.json").writeText("[{ broken")
        TakeStore(takesDir).recoverUnlisted(keep = false)
        assertTrue(audio.exists())
        val store = TakeStore(takesDir)
        store.recoverUnlisted(keep = true)
        assertEquals(1, store.takes.value.size)
    }

    @Test
    fun aDiscardedRecordingDoesNotComeBack() {
        val id = UUID.randomUUID().toString()
        val store = TakeStore(takesDir)
        val aside = store.setAside(cutOff(id))
        assertEquals("$id.wav", store.takeBack(aside).name)

        store.setAside(File(takesDir, "$id.wav"))
        val next = TakeStore(takesDir)
        next.recoverUnlisted(keep = true)
        assertTrue(next.takes.value.isEmpty())
        assertEquals(emptyList<String>(), takesDir.list()!!.filter { it.endsWith(".wav") })
    }

    // ---- What may not be kept -------------------------------------------------

    @Test
    fun aTemporaryTakeIsShownButNeverWrittenDown() {
        val store = TakeStore(takesDir)
        val audio = store.newTemporaryAudioFile("shared").apply { writeBytes(ByteArray(10)) }
        store.addTemporary(Take(id = "shared", audioFileName = audio.name))
        store.update("shared") { it.copy(state = TakeState.WRITTEN, text = "a voice message") }

        assertEquals("a voice message", store.take("shared")?.text)
        assertEquals("a voice message", store.temporary.value.single().text)
        assertTrue(store.takes.value.isEmpty())
        assertFalse(File(takesDir, "takes.json").exists())

        store.delete("shared")
        assertNull(store.take("shared"))
        assertFalse(audio.exists())

        audio.writeBytes(ByteArray(10))
        TakeStore(takesDir)
        assertFalse("left behind when the app was ended", audio.exists())
    }

    @Test
    fun withNeverWordsStayUntilTheirPageIsClosed() {
        val context = FakeTestContext(tmp.root)
        val store = TakeStore(takesDir)
        val controller = controller(store, context)
        store.add(Take(id = "again", state = TakeState.WRITTEN, text = "tried again"))
        store.add(Take(id = "failed", state = TakeState.FAILED))

        controller.closeTakePage("again")
        assertEquals("History is kept", 2, store.takes.value.size)

        controller.settings.setKeepDictations(KeepDictations.NEVER)
        controller.closeTakePage("again")
        controller.closeTakePage("failed")
        assertEquals("a failed one can still be tried again", listOf("failed"), store.takes.value.map { it.id })
    }

    @Test
    fun ghostModeIsStillOnAfterTheAppIsEnded() {
        val context = FakeTestContext(tmp.root)
        val settings = AppSettings(context)
        val ghost = GhostModeController(settings.state.value.ghostMode, settings::setGhostMode)
        assertFalse(ghost.isActive.value)
        ghost.setActive(true)
        assertTrue(AppSettings(context).state.value.ghostMode)
        ghost.toggle()
        assertFalse(AppSettings(context).state.value.ghostMode)
    }

    // ---- What the pages and the keyboard show ----------------------------------

    @Test
    fun aGhostTakeIsShownBeforeHistoryUntilItIsClosed() {
        val take = Take(state = TakeState.WRITTEN, text = "only here")
        fun content(ui: DictationUiState, history: Boolean = true, covers: Boolean = false) =
            StageContent.of(ui, showsHistory = history, coversText = covers)

        assertEquals(StageContent.GHOST, content(DictationUiState(ghostResults = listOf(take))))
        assertEquals(StageContent.GHOST, content(DictationUiState(ghostResults = listOf(take)), covers = true))
        assertEquals(StageContent.GHOST, content(DictationUiState(ghostWritingIds = setOf("a"), isTranscribing = true)))
        assertEquals(StageContent.LISTENING, content(DictationUiState(ghostResults = listOf(take), isRecording = true)))
        assertEquals(StageContent.PAUSED, content(DictationUiState(isRecording = true, paused = true)))
        assertEquals(StageContent.HISTORY, content(DictationUiState(stageResult = take, isTranscribing = true)))
        assertEquals(StageContent.RESULT, content(DictationUiState(stageResult = take), history = false))
        assertEquals(StageContent.EMPTY, content(DictationUiState(stageResult = take), history = false, covers = true))
        assertEquals(StageContent.WRITING, content(DictationUiState(isTranscribing = true), history = false))
    }

    @Test
    fun walkModeSaysWhenNothingRecords() {
        assertEquals(WalkState.OFF, WalkState.of(DictationUiState()))
        assertEquals(WalkState.OFF, WalkState.of(DictationUiState(isTranscribing = true)))
        assertEquals(WalkState.ON, WalkState.of(DictationUiState(isRecording = true)))
        assertEquals(WalkState.MUTED, WalkState.of(DictationUiState(isRecording = true, paused = true)))
    }

    @Test
    fun theKeyboardEndsOnlyRecordingsItBegan() {
        fun mic(ui: DictationUiState, model: Boolean = true, allowed: Boolean = true) = ImeMic.of(ui, model, allowed)

        assertEquals(ImeMic.READY, mic(DictationUiState()))
        assertEquals(ImeMic.LISTENING, mic(DictationUiState(isRecording = true, fromKeyboard = true)))
        assertEquals(ImeMic.APP_PAUSED, mic(DictationUiState(isRecording = true, paused = true)))
        assertEquals(ImeMic.APP_RECORDING, mic(DictationUiState(isRecording = true)))
        assertEquals(ImeMic.WRITING, mic(DictationUiState(isTranscribing = true)))
        assertEquals(ImeMic.NEEDS_MODEL, mic(DictationUiState(), model = false, allowed = false))
        assertEquals(ImeMic.NEEDS_MICROPHONE, mic(DictationUiState(), allowed = false))
    }

    // ---- A long Ghost take --------------------------------------------------------

    @Test
    fun soundInMemoryGrowsInBlocksAndKeepsWhatFittedWhenMemoryRunsOut() {
        var room = true
        val sound = PcmBlocks(blockSamples = 4) { room }
        assertTrue(sound.append(shortArrayOf(1, 2, 3, 99), 3))
        assertTrue(sound.append(shortArrayOf(4, 5, 6), 3))
        assertEquals(6, sound.size)
        val expected = FloatArray(4) { (it + 2) / 32768f }
        assertArrayEquals(expected, sound.floats(1, 5), 0f)

        room = false
        assertFalse(sound.append(shortArrayOf(7, 8, 9, 10), 4))
        assertEquals("the open block is filled first", 8, sound.size)
        assertEquals(8 / 32768f, sound.floats(7, 8).single(), 0f)

        sound.wipe()
        assertEquals(0, sound.size)
    }

    @Test
    fun aRecordingLeavesTheMemoryItsWordsNeed() {
        val mb = 1024L * 1024
        assertTrue(MemoryRoom.fits(2 * mb, max = 256 * mb, used = 180 * mb))
        assertFalse(MemoryRoom.fits(2 * mb, max = 256 * mb, used = 191 * mb))
        // A small heap keeps a third, so that a recording can begin at all.
        assertTrue(MemoryRoom.fits(2 * mb, max = 96 * mb, used = 60 * mb))
        assertFalse(MemoryRoom.fits(2 * mb, max = 96 * mb, used = 63 * mb))
    }

    // ---- Voice Lock in both kinds of take --------------------------------------

    private fun words(vararg timed: Triple<String, Long, Long>) = timed.map { NativeTimedWord(it.first, it.second, it.third) }

    @Test
    fun aLongTakeIsFilteredInPartsThatCutNoWord() {
        val rate = WavFile.SAMPLE_RATE
        val heard = words(
            Triple("one", 0L, 900L), Triple("two", 1_800L, 2_300L), Triple("three", 2_500L, 2_900L), Triple("four", 3_500L, 3_900L),
        )
        assertEquals(listOf(VoicePart(0, 4 * rate, 0..3)), VoicePart.of(heard, 4 * rate, 4 * rate))

        val parts = VoicePart.of(heard, 4 * rate, 2 * rate)
        assertEquals(listOf(0..1, 2..3), parts.map { it.words })
        assertEquals("the word across the middle stays whole", (2.3 * rate).toInt(), parts[0].to)
        assertEquals(parts[0].to, parts[1].from)
        assertEquals(4 * rate, parts[1].to)
    }

    @Test
    fun voiceLockLeavesTheSameWordsInAGhostTakeAsInAnyOther() {
        val heard = words(Triple("mine", 0L, 500L), Triple("theirs", 600L, 900L), Triple("mine again", 2_000L, 2_500L))
        val whole = VoicePart(0, 100, 0..2)
        fun of(vararg results: Pair<VoicePart, VoiceLockWordFilterResult>, requires: Boolean = true) =
            FollowedVoice.of("raw text", heard, results.toList(), requires)
        val matched = VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SPEAKER_MATCHED)
        val unsure = VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.TOO_SHORT)

        assertEquals(FollowedVoice("raw text", heard), of(whole to matched))
        assertEquals(FollowedVoice("raw text", heard), of(whole to unsure, requires = false))
        assertTrue(of(whole to unsure).suppressedAll)
        val others = of(whole to VoiceLockWordFilterResult.SuppressAll(0.1f))
        assertTrue(others.suppressedAll)
        assertEquals("kept for Show it anyway", "raw text", others.text)

        val some = of(whole to VoiceLockWordFilterResult.KeepSubset(listOf(0, 2)))
        assertEquals("mine mine again", some.text)
        assertTrue(some.partial)

        val inParts = of(
            VoicePart(0, 50, 0..1) to VoiceLockWordFilterResult.KeepSubset(listOf(0)),
            VoicePart(50, 100, 2..2) to matched,
        )
        assertEquals("mine mine again", inParts.text)
        assertEquals(listOf(heard[0], heard[2]), inParts.words)
    }

    // ---- Always write it this way ---------------------------------------------------

    @Test
    fun aWordIsTaughtOnlyWhenAsked() {
        val book = WordBook(File(tmp.root, "taught.json"))
        val take = Take(
            text = "Ask Mikel about it",
            words = listOf("ask", "Mikel", "about", "it").mapIndexed { i, w -> TimedWord(w, i * 0.4, i * 0.4 + 0.3) },
            state = TakeState.WRITTEN,
        )
        val once = TapWordFixer.applyFix(take, 1, "Mikkel", book, always = false)
        assertEquals("Ask Mikkel about it", once.text)
        assertTrue(book.entries.value.isEmpty())

        TapWordFixer.applyFix(take, 1, "Mikkel", book, always = true)
        assertEquals("Mikkel", book.entries.value.single().written)
    }

    @Test
    fun ordinaryWordsAreNotTaughtUnlessAsked() {
        for (word in listOf("their", "there", "They're", "to", "two", "и", "ы", "который", "because", "können", "είναι", "")) {
            assertTrue(word, OrdinaryWords.contains(word))
        }
        for (word in listOf("Kubernetes", "Mikkel", "Кубернетис", "Anthropic")) {
            assertFalse(word, OrdinaryWords.contains(word))
        }
    }
}
