package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.Continuation
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.FollowedVoice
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
import com.waiwai.openramble.model.WalkState
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.ImeMic
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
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
import java.util.concurrent.Executor
import java.util.concurrent.Executors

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
    ) = DictationController(
        context = context,
        scope = TestScope(),
        store = store,
        wordBook = WordBook(File(tmp.root, "words.json")),
        settings = AppSettings(context),
        engine = SpeechEngine(),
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
    fun clearAllDoesNotResurrectRecordingsAfterACrashBeforeFilesAreDeleted() {
        val later = ArrayDeque<Runnable>()
        val store = TakeStore(takesDir, disk = Executor { later += it })
        val ids = listOf(UUID.randomUUID().toString(), UUID.randomUUID().toString())
        for (id in ids) {
            WavFile.writePcm16(File(takesDir, "$id.wav"), ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
            store.add(Take(id = id, durationSec = 1.0, audioFileName = "$id.wav", text = "private", state = TakeState.WRITTEN))
        }
        while (later.isNotEmpty()) later.removeFirst().run()

        store.clearAll()
        // Commit only the empty index; process dies before file-deletion tasks run.
        later.removeFirst().run()
        assertTrue("file deletion tasks have not run yet", later.isNotEmpty())

        val next = TakeStore(takesDir)
        controller(next)
        assertTrue("deleted recordings must not come back", next.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), takesDir.list()!!.toList())
    }

    @Test
    fun aWritingTakeMarkedForDeliveryDoesNotResurrectAfterACrash() {
        val later = ArrayDeque<Runnable>()
        val store = TakeStore(takesDir, disk = Executor { later += it })
        val id = UUID.randomUUID().toString()
        val audio = File(takesDir, "$id.wav")
        WavFile.writePcm16(audio, ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
        store.add(Take(id = id, durationSec = 1.0, audioFileName = audio.name, state = TakeState.WRITING))
        while (later.isNotEmpty()) later.removeFirst().run()

        store.clearAll(keepReading = setOf(id))
        later.removeFirst().run()
        assertTrue("still readable while words are being written", audio.exists())

        // Process dies before delivery finishes.
        val next = TakeStore(takesDir)
        controller(next)
        assertTrue("marked writing take must not recover after crash", next.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), takesDir.list()!!.toList())
    }

    @Test
    fun queuedUndoSupersededByClearAllDoesNotResurrectRecordingAfterCrash() {
        val later = ArrayDeque<Runnable>()
        val store = TakeStore(takesDir, disk = Executor { later += it })
        val id = UUID.randomUUID().toString()
        WavFile.writePcm16(File(takesDir, "$id.wav"), ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
        store.add(Take(id = id, durationSec = 1.0, audioFileName = "$id.wav", text = "private", state = TakeState.WRITTEN))
        while (later.isNotEmpty()) later.removeFirst().run()

        // Delete, Undo, then Delete all while the disk worker is backed up.
        assertTrue(store.remove(id))
        store.putBack()
        store.clearAll()
        // Run every queued index/undo task, stopping before the final file-deletion task.
        while (later.size > 1) later.removeFirst().run()
        assertEquals("deletion task has not run yet", 1, later.size)

        val next = TakeStore(takesDir)
        controller(next)
        assertTrue("superseded Undo must not resurrect deleted recording", next.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), takesDir.list()!!.toList())
    }

    @Test
    fun clearAllDuringImportDecodeDoesNotResurrectImportAsRecording() {
        val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
        val scope = CoroutineScope(SupervisorJob() + main)
        try {
            val context = FakeTestContext(tmp.root)
            val store = TakeStore(takesDir)
            val readyEngine = object : SpeechEngine() {
                override val isReady = true
            }
            val dictation = DictationController(
                context = context,
                scope = scope,
                store = store,
                wordBook = WordBook(File(tmp.root, "words.json")),
                settings = AppSettings(context),
                engine = readyEngine,
            )
            val allowWrite = CompletableDeferred<Unit>()
            val wroteAudio = CompletableDeferred<Unit>()
            val allowFinish = CompletableDeferred<Unit>()
            runBlocking {
                withContext(main) {
                    dictation.importExternalAudio(asVoiceNoteSheet = false) { out ->
                        allowWrite.await()
                        WavFile.writePcm16(out, ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
                        wroteAudio.complete(Unit)
                        allowFinish.await()
                        1.0
                    }
                    assertEquals(1, store.takes.value.size)
                    // Delete all before the decoder creates its output WAV.
                    dictation.clearAllTakes()
                }
                allowWrite.complete(Unit)
                withTimeout(5_000L) { wroteAudio.await() }

                // Process dies right after audio bytes hit disk, before the import coroutine finishes.
                val afterCrash = File(tmp.root, "import-crash").also { takesDir.copyRecursively(it) }
                val recovered = TakeStore(afterCrash)
                controller(recovered)
                assertTrue("deleted import must not come back as a recording", recovered.takes.value.isEmpty())
                assertEquals(listOf("takes.json"), afterCrash.list()!!.toList())

                allowFinish.complete(Unit)
                // Wait for the import coroutine to clean up its temporary output file.
                val deadline = System.nanoTime() + 5_000_000_000L
                while (takesDir.list()!!.toList() != listOf("takes.json") && System.nanoTime() < deadline) {
                    Thread.sleep(5)
                }
                assertEquals(listOf("takes.json"), takesDir.list()!!.toList())
                assertTrue(store.takes.value.isEmpty())
            }
        } finally {
            scope.cancel()
            main.close()
        }
    }

    @Test
    fun clearAllAfterContinuationMergeDoesNotResurrectOriginalRecording() {
        val later = ArrayDeque<Runnable>()
        val store = TakeStore(takesDir, disk = Executor { later += it })
        val origId = UUID.randomUUID().toString()
        val origAudio = store.newAudioFile(origId)
        WavFile.writePcm16(origAudio, ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
        store.add(Take(id = origId, durationSec = 1.0, audioFileName = origAudio.name, text = "First.", state = TakeState.WRITTEN))

        val partId = UUID.randomUUID().toString()
        val partAudio = store.newAudioFile(partId)
        WavFile.writePcm16(partAudio, ShortArray(WavFile.SAMPLE_RATE) { 2_000 })
        store.add(Take(id = partId, durationSec = 1.0, audioFileName = partAudio.name, state = TakeState.WRITING))
        while (later.isNotEmpty()) later.removeFirst().run()

        val merged = Continuation.append(
            store = store,
            takeId = origId,
            segmentText = "Second.",
            segmentWords = listOf(TimedWord("Second.", 0.1, 0.5)),
            segmentDurationSec = 1.0,
            segmentAudio = partAudio,
            segmentTakeId = partId,
        )
        assertTrue(merged != null)
        // Clear all before the merge's queued file deletions run.
        store.clearAll()
        later.removeFirst().run()
        assertTrue("file deletion tasks have not run yet", later.isNotEmpty())

        val next = TakeStore(takesDir)
        controller(next)
        assertTrue("superseded original must not come back after Delete all", next.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), takesDir.list()!!.toList())
    }

    @Test
    fun continuationRejectsMergeWhenAddedPartWasDeleted() {
        val store = TakeStore(takesDir)
        val baseId = UUID.randomUUID().toString()
        val baseAudio = store.newAudioFile(baseId)
        WavFile.writePcm16(baseAudio, ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
        val base = Take(id = baseId, durationSec = 1.0, audioFileName = baseAudio.name, text = "First.", state = TakeState.WRITTEN)
        store.add(base)

        val partId = UUID.randomUUID().toString()
        val partAudio = store.newAudioFile(partId)
        WavFile.writePcm16(partAudio, ShortArray(WavFile.SAMPLE_RATE) { 2_000 })
        store.add(Take(id = partId, durationSec = 1.0, audioFileName = partAudio.name, state = TakeState.WRITING))

        // Single deletion keeps the writing part's WAV readable while removing its live row.
        assertTrue(store.remove(partId))
        assertTrue(partAudio.exists())

        val merged = Continuation.append(
            store = store,
            takeId = baseId,
            segmentText = "Second.",
            segmentWords = listOf(TimedWord("Second.", 0.1, 0.5)),
            segmentDurationSec = 1.0,
            segmentAudio = partAudio,
            segmentTakeId = partId,
        )
        assertNull("deleted added part must not be merged", merged)
        assertEquals(base, store.take(baseId))
        assertEquals(setOf("takes.json", baseAudio.name, partAudio.name, "temp-${partAudio.name}"), takesDir.list()!!.toSet())
    }

    @Test
    fun choosingNeverClearsWritingTakesOnDiskWhileAgeCleanupKeepsThem() {
        val later = ArrayDeque<Runnable>()
        val store = TakeStore(takesDir, disk = Executor { later += it })
        val context = FakeTestContext(tmp.root)
        val dictation = controller(store, context)
        val now = 100L * 86_400_000L

        val oldId = UUID.randomUUID().toString()
        WavFile.writePcm16(File(takesDir, "$oldId.wav"), ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
        store.add(Take(id = oldId, createdAtMs = now - 10L * 86_400_000L, durationSec = 1.0, audioFileName = "$oldId.wav", text = "Old.", state = TakeState.WRITTEN))

        val writingId = UUID.randomUUID().toString()
        WavFile.writePcm16(File(takesDir, "$writingId.wav"), ShortArray(WavFile.SAMPLE_RATE) { 1_000 })
        store.add(Take(id = writingId, createdAtMs = now, durationSec = 1.0, audioFileName = "$writingId.wav", state = TakeState.WRITING))
        while (later.isNotEmpty()) later.removeFirst().run()

        // Routine age clean-up drops old completed takes and keeps a writing take.
        dictation.settings.setKeepDictations(KeepDictations.DAYS_7)
        dictation.applyRetention(now)
        while (later.isNotEmpty()) later.removeFirst().run()
        assertEquals(listOf(writingId), store.takes.value.map { it.id })

        // Choosing Never detects even a lone writing take and clears it like Delete all.
        assertTrue(dictation.deletesDictations(KeepDictations.NEVER, now))
        dictation.settings.setKeepDictations(KeepDictations.NEVER)
        dictation.applyRetention(now)
        later.removeFirst().run()
        assertTrue(store.takes.value.isEmpty())

        val next = TakeStore(takesDir)
        controller(next)
        assertTrue("confirmed Never must not leave a writing take recoverable on crash", next.takes.value.isEmpty())
        assertEquals(listOf("takes.json"), takesDir.list()!!.toList())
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
    fun withNeverOnlyWhatStillNeedsThePersonIsThereAfterAStart() {
        val never = FakeTestContext(tmp.root)
        AppSettings(never).setKeepDictations(KeepDictations.NEVER)
        val cutOff = cutOff(UUID.randomUUID().toString())
        TakeStore(takesDir).apply {
            add(Take(id = "read", state = TakeState.WRITTEN, text = "read"))
            add(Take(id = "silent", state = TakeState.SILENT, audioFileName = cutOff("silent").name))
            add(Take(id = "no sound", state = TakeState.FAILED, audioFileName = "gone.wav"))
            add(Take(id = "waits", state = TakeState.WRITTEN, text = "nobody saw it", unseen = true))
        }
        val store = TakeStore(takesDir)
        controller(store, never)
        assertTrue("never written", cutOff.exists())
        assertEquals(setOf(cutOff.nameWithoutExtension, "waits"), store.takes.value.map { it.id }.toSet())
    }

    @Test
    fun withNeverWhatHasNoWordsGoesWhenTheAppIsClosed() {
        val never = FakeTestContext(tmp.root)
        AppSettings(never).setKeepDictations(KeepDictations.NEVER)
        val store = TakeStore(takesDir)
        val controller = controller(store, never)
        val silent = cutOff("silent")
        store.add(Take(id = "silent", state = TakeState.SILENT, audioFileName = silent.name))
        store.add(Take(id = "failed", state = TakeState.FAILED, audioFileName = cutOff("failed").name))
        store.add(Take(id = "theirs", state = TakeState.WRITTEN, text = "another voice", voiceLockSuppressed = true))
        store.add(Take(id = "waits", state = TakeState.WRITTEN, text = "nobody saw it", unseen = true))

        controller.closeTakePage("theirs")
        assertEquals("Voice Lock can be wrong", 4, store.takes.value.size)
        controller.onClosed()
        assertEquals(setOf("failed", "waits"), store.takes.value.map { it.id }.toSet())
        assertFalse(silent.exists())
    }

    @Test
    fun copiesAndroidLeftBehindAreDeletedAtTheNextStart() {
        val context = FakeTestContext(tmp.root)
        val left = listOf("openramble-import-1.tmp", "openramble-teach-1.wav").map { File(context.cacheDir, it) }
        val foreign = File(context.cacheDir, "something else")
        val now = File(context.cacheDir, "openramble-import-2.tmp")
        (left + foreign + now).forEach { it.writeText("x") }
        left.forEach { it.setLastModified(System.currentTimeMillis() - 60_000) }
        now.setLastModified(System.currentTimeMillis() + 60_000)
        controller(TakeStore(takesDir), context)
        assertEquals("one that is being read now stays", setOf(foreign, now), context.cacheDir.listFiles()!!.toSet())
    }

    @Test
    fun aTakeThatWasBeingWrittenAgainKeepsItsWords() {
        TakeStore(takesDir).add(Take(id = "again", state = TakeState.WRITING, text = "said before", audioFileName = cutOff("again").name))
        val found = TakeStore(takesDir).take("again")!!
        assertTrue(found.hasWords)
        assertEquals("said before", found.text)
    }

    @Test
    fun aListThatCannotBeReadDeletesNoSound() {
        val audio = cutOff(UUID.randomUUID().toString())
        File(takesDir, "takes.json").writeText("[{ broken")
        val store = TakeStore(takesDir)
        store.recoverUnlisted()
        assertTrue(audio.exists())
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
        next.recoverUnlisted()
        assertTrue(next.takes.value.isEmpty())
        assertEquals(emptyList<String>(), takesDir.list()!!.filter { it.endsWith(".wav") })
    }

    @Test
    fun aRecordingThatCouldNotBeSetAsideIsTakenBackWhole() {
        val store = TakeStore(takesDir)
        val audio = cutOff("here")
        File(takesDir, "temp-here.wav/full").mkdirs()
        val aside = store.setAside(audio)
        assertEquals("the disk refused", audio, aside)
        assertTrue(store.takeBack(aside).exists())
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

    /** Settings asks before a shorter time deletes something, and only then. */
    @Test
    fun aShorterTimeSaysWhetherItDeletesSomething() {
        val store = TakeStore(takesDir)
        val controller = controller(store)
        val now = 100L * 86_400_000L
        assertFalse("nothing is there", controller.deletesDictations(KeepDictations.NEVER, now))

        store.add(Take(id = "old", state = TakeState.WRITTEN, text = "old", createdAtMs = now - 10L * 86_400_000L))
        val deleting = KeepDictations.entries.filter { controller.deletesDictations(it, now) }
        assertEquals(listOf(KeepDictations.DAYS_7, KeepDictations.HOURS_24, KeepDictations.NEVER), deleting)

        controller.settings.setKeepDictations(KeepDictations.DAYS_7)
        assertFalse("chosen already", controller.deletesDictations(KeepDictations.DAYS_7, now))
    }

    // ---- What the pages and the keyboard show ----------------------------------

    @Test
    fun theStageShowsWhatIsHappeningBeforeHistory() {
        val take = Take(state = TakeState.WRITTEN, text = "written")
        fun content(ui: DictationUiState, keeps: Boolean = true, takes: Boolean = true, covers: Boolean = false) =
            StageContent.of(ui, keeps = keeps, hasTakes = takes, coversText = covers)

        assertEquals(StageContent.LISTENING, content(DictationUiState(stageResult = take, isRecording = true)))
        assertEquals(StageContent.PAUSED, content(DictationUiState(isRecording = true, paused = true)))
        assertEquals(StageContent.HISTORY, content(DictationUiState(stageResult = take, isTranscribing = true)))
        assertEquals(StageContent.EMPTY, content(DictationUiState(), takes = false))
        // With "Never" the words stand on the page, and a take that failed can still be reached.
        assertEquals(StageContent.RESULT, content(DictationUiState(stageResult = take), keeps = false))
        assertEquals(StageContent.WRITING, content(DictationUiState(isTranscribing = true), keeps = false))
        assertEquals(StageContent.HISTORY, content(DictationUiState(), keeps = false))
        assertEquals(StageContent.EMPTY, content(DictationUiState(stageResult = take), keeps = false, takes = false, covers = true))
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

    // ---- Voice Lock -------------------------------------------------------------

    private fun words(vararg timed: Triple<String, Long, Long>) = timed.map { NativeTimedWord(it.first, it.second, it.third) }

    @Test
    fun voiceLockKeepsTheWordsItLeavesOut() {
        val heard = words(Triple("mine", 0L, 500L), Triple("theirs", 600L, 900L), Triple("mine again", 2_000L, 2_500L))
        fun of(result: VoiceLockWordFilterResult, requires: Boolean = true) =
            FollowedVoice.of("raw text", heard, result, requires)
        val matched = VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.SPEAKER_MATCHED)
        val unsure = VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.TOO_SHORT)

        assertEquals(FollowedVoice("raw text", heard), of(matched))
        assertEquals(FollowedVoice("raw text", heard), of(unsure, requires = false))
        assertTrue(of(unsure).suppressedAll)
        val others = of(VoiceLockWordFilterResult.SuppressAll(0.1f))
        assertTrue(others.suppressedAll)
        assertEquals("kept for Show text", "raw text", others.text)

        val some = of(VoiceLockWordFilterResult.KeepSubset(listOf(0, 2)))
        assertEquals("mine mine again", some.text)
        assertEquals(listOf(heard[0], heard[2]), some.words)
        assertTrue(some.partial)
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
