package com.waiwai.openramble

import com.waiwai.openramble.engine.Decision
import com.waiwai.openramble.engine.EngineWork
import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.Pause
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.model.LiveSegmentStream
import com.waiwai.openramble.model.StreamedResult
import com.waiwai.openramble.model.ThinkingPauses
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

/** The words are recognized at a pause, in case the recording ends there, and nothing is lost when it does not. */
class LiveSegmentStreamTest {
    private class Engine : LiveSegmentStream.Engine {
        /** How many samples were asked for, one after the other. */
        val asked = CopyOnWriteArrayList<Int>()
        val calledOff = CopyOnWriteArrayList<EngineWork>()
        val shown = CopyOnWriteArrayList<String>()
        val madeRoom = CopyOnWriteArrayList<Boolean>()

        /** What is asked for now goes on until this says that it is done. */
        @Volatile
        var waitsFor: CompletableDeferred<Unit>? = null
        var status = "ok"
        var isQuiet = true

        /** Writing a draft goes on until this says that it is done. */
        @Volatile
        var draftWaitsFor: CompletableDeferred<Unit>? = null

        override suspend fun recognize(samples: FloatArray, work: EngineWork): RecognizeResult {
            asked += samples.size
            waitsFor?.await()
            if (work in calledOff) return RecognizeResult("aborted")
            val words = listOf(NativeTimedWord("said", 100, 200))
            return RecognizeResult(status, " ${samples.size / RATE} s ", words)
        }

        override fun callOff(work: EngineWork) {
            work.isOver = true
            calledOff += work
        }

        override suspend fun isQuietAfter(samples: FloatArray, cut: Int) = isQuiet
        override fun makeRoom(forPhrase: Boolean) {
            madeRoom += forPhrase
        }
        override suspend fun show(recognized: StreamedResult) {
            shown += recognized.texts.joinToString(" ")
            draftWaitsFor?.await()
        }
    }

    /** One second is to be heard again for every piece. */
    private class Pauses : ThinkingPauses {
        /** Where each piece began, how long it is, and whether it is kept. */
        val pieces = CopyOnWriteArrayList<Triple<Int, Int, Boolean>>()
        val waiting = CopyOnWriteArrayList<FloatArray>()
        val answers = CopyOnWriteArrayList<List<NativeTimedWord>?>()
        var isClosed = false

        override fun hear(words: List<NativeTimedWord>, samples: FloatArray, base: Int, isKept: Boolean) {
            pieces += Triple(base / RATE, samples.size / RATE, isKept)
            waiting += FloatArray(RATE)
        }

        override fun next(): FloatArray? = waiting.firstOrNull()
        override fun heard(words: List<NativeTimedWord>?) {
            waiting.removeAt(0)
            answers += words
        }
        override fun settled(text: String, words: List<NativeTimedWord>) = null
        override fun close() {
            isClosed = true
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val engine = Engine()
    private var decision: Decision? = null
    private var isClosed = false
    private var stream = stream()

    private fun stream(restAfterDraft: Long = 4, pauses: ThinkingPauses? = null) = LiveSegmentStream(
        scope, engine, { _, _ -> decision.also { decision = null } }, { isClosed = true }, restAfterDraft, pauses,
    )

    @After
    fun end() = scope.cancel()

    /** So many seconds more are heard, and at the end of them the decider decides. */
    private fun hear(seconds: Int, decides: Pause? = null, about: Int = seconds) {
        repeat(seconds) {
            if (it == seconds - 1 && decides != null) decision = Decision(decides, about * RATE)
            stream.onFrame(FloatArray(RATE))
        }
    }

    private fun until(what: String, isSo: () -> Boolean) = runBlocking {
        val end = System.nanoTime() + 10_000_000_000
        while (!isSo()) {
            assertTrue("never: $what", System.nanoTime() < end)
            delay(1)
        }
    }

    private fun finish(): StreamedResult = runBlocking { withTimeout(10_000) { stream.finish() } }

    @Test
    fun theWordsAreThereWhenItEndsAtAPause() {
        hear(5, Pause.MAY_BE_THE_END, about = 4)
        until("shown") { engine.shown == listOf("4 s") }
        assertTrue("the preview has nothing to add", stream.isAhead)
        hear(1)
        val streamed = finish()
        assertEquals("one recognition, for the draft and for the end", listOf(4 * RATE), engine.asked)
        assertTrue("no phrase has ended", streamed.texts.isEmpty())
        assertEquals(listOf("4 s"), streamed.withEarly!!.texts)
        assertEquals(4 * RATE, streamed.withEarly!!.samples)
        assertEquals(100L, streamed.withEarly!!.words.single().single().t0Ms)
        assertTrue(isClosed)
    }

    @Test
    fun whatRunsWhenItEndsIsWaitedFor() = runBlocking {
        engine.waitsFor = CompletableDeferred()
        hear(5, Pause.MAY_BE_THE_END, about = 4)
        until("it runs") { engine.asked.size == 1 }
        val end = async(Dispatchers.Default) { stream.finish() }
        delay(50)
        assertFalse(end.isCompleted)
        engine.waitsFor!!.complete(Unit)
        assertEquals(listOf("4 s"), end.await().withEarly!!.texts)
        assertTrue(engine.calledOff.isEmpty())
    }

    @Test
    fun speakingOnCallsItOffAndTheNextPauseHearsAllOfIt() {
        engine.waitsFor = CompletableDeferred()
        hear(20, Pause.MAY_BE_THE_END, about = 19)
        until("it runs") { engine.asked.size == 1 }
        hear(1, Pause.GOES_ON)
        assertEquals("at once", 1, engine.calledOff.size)
        assertFalse(stream.isAhead)
        engine.waitsFor!!.complete(Unit)
        hear(3, Pause.MAY_BE_THE_END, about = 23)
        until("shown") { engine.shown.isNotEmpty() }
        val streamed = finish()
        assertEquals(listOf(19 * RATE, 23 * RATE), engine.asked)
        assertEquals(listOf("23 s"), streamed.withEarly!!.texts)
        assertEquals("what was called off is not shown", listOf("23 s"), engine.shown)
    }

    @Test
    fun speakingOnToTheEndLeavesNothingEarly() {
        hear(5, Pause.MAY_BE_THE_END)
        until("shown") { engine.shown.isNotEmpty() }
        hear(2, Pause.GOES_ON)
        val streamed = finish()
        assertNull(streamed.withEarly)
        assertFalse("and the recording is written as ever", streamed.failed)
    }

    @Test
    fun whatIsCalledOffBeforeItsTurnNeverBegins() {
        engine.waitsFor = CompletableDeferred()
        hear(16, Pause.PHRASE_ENDS)
        until("the phrase runs") { engine.asked.size == 1 }
        hear(5, Pause.MAY_BE_THE_END)
        hear(1, Pause.GOES_ON)
        engine.waitsFor!!.complete(Unit)
        assertEquals(listOf("16 s"), finish().texts)
        assertEquals(listOf(16 * RATE), engine.asked)
    }

    @Test
    fun aFailureLeavesThePhrasesAsTheyAre() {
        hear(16, Pause.PHRASE_ENDS)
        until("the phrase is there") { engine.shown.isNotEmpty() }
        for (wrong in listOf("error", "aborted")) {
            engine.status = wrong
            hear(5, Pause.MAY_BE_THE_END)
            hear(1, Pause.GOES_ON)
        }
        hear(3, Pause.MAY_BE_THE_END, about = 9)
        val streamed = finish()
        assertFalse(streamed.failed)
        assertEquals(listOf("16 s"), streamed.texts)
        assertNull(streamed.withEarly)
    }

    @Test
    fun aFailedPhraseStillEndsAllOfIt() {
        engine.status = "error"
        hear(16, Pause.PHRASE_ENDS)
        until("tried") { engine.asked.size == 1 }
        hear(5, Pause.MAY_BE_THE_END)
        assertTrue(finish().failed)
        assertEquals(1, engine.asked.size)
    }

    // ---- The pause gets longer, and ends a phrase ------------------------------------

    @Test
    fun aPauseThatEndsThePhraseNeedsNoSecondRecognition() {
        hear(17, Pause.MAY_BE_THE_END)
        hear(1, Pause.PHRASE_ENDS, about = 16)
        hear(4, Pause.MAY_BE_THE_END)
        val streamed = finish()
        assertEquals(listOf(17 * RATE, 4 * RATE), engine.asked)
        assertEquals(listOf("17 s"), streamed.texts)
        assertEquals("it is cut where the pause was cut", listOf(16 * RATE), streamed.sampleCounts)
        assertEquals(listOf("17 s", "4 s"), streamed.withEarly!!.texts)
        assertEquals(20 * RATE, streamed.withEarly!!.samples)
        assertEquals("the preview ends with the first phrase", listOf(false, true, false), engine.madeRoom)
    }

    @Test
    fun aWhisperBeforeTheCutIsHeardWithItsPhrase() {
        engine.isQuiet = false
        hear(14, Pause.MAY_BE_THE_END)
        hear(4, Pause.PHRASE_ENDS, about = 16)
        assertEquals(listOf("16 s"), finish().texts)
        assertEquals(listOf(14 * RATE, 16 * RATE), engine.asked)
    }

    // ---- What it costs ---------------------------------------------------------------

    /** Three seconds after a phrase are recognized together with it, so alone they would be in vain. */
    @Test
    fun aShortEndingIsNotRecognizedAlone() {
        hear(16, Pause.PHRASE_ENDS)
        hear(2, Pause.MAY_BE_THE_END)
        assertNull(finish().withEarly)
        assertEquals(listOf(16 * RATE), engine.asked)
    }

    @Test
    fun workInVainStaysUnderATenthOfTheRecording() {
        engine.waitsFor = CompletableDeferred()
        // At each pause the phone works for two seconds, and is not done when the person speaks on.
        fun stopToThink() {
            hear(8, Pause.MAY_BE_THE_END)
            hear(2, Pause.GOES_ON)
        }
        stopToThink()
        assertEquals(1, engine.calledOff.size)
        stopToThink()
        assertEquals("2 of 18 s are too much", 1, engine.calledOff.size)
        stopToThink()
        assertEquals("2 of 28 s are not", 2, engine.calledOff.size)
        engine.waitsFor!!.complete(Unit)
    }

    @Test
    fun workThatWasDoneInThePauseIsNotInVain() {
        repeat(5) {
            hear(3, Pause.MAY_BE_THE_END)
            until("done") { engine.shown.size == it + 1 }
            hear(2, Pause.GOES_ON)
        }
        assertEquals(5, engine.asked.size)
    }

    /** The text of an hour takes a while, and a phone may be slow. */
    @Test
    fun nothingWaitsForADraft() {
        engine.draftWaitsFor = CompletableDeferred()
        for (phrase in 1..3) {
            hear(15 + phrase, Pause.PHRASE_ENDS)
            until("the draft of the first phrase is being written") { engine.shown.isNotEmpty() }
        }
        until("the phrases go on") { engine.asked.size == 3 }
        assertEquals(listOf("16 s", "17 s", "18 s"), finish().texts)
        assertEquals("one at a time", listOf("16 s"), engine.shown)
    }

    /** What waits to be written when the recording ends is not written any more, however quick the drafts are. */
    @Test
    fun noDraftIsWrittenAfterTheEnd() {
        stream = stream(restAfterDraft = 0)
        engine.draftWaitsFor = CompletableDeferred()
        hear(16, Pause.PHRASE_ENDS)
        until("the first is being written") { engine.shown.size == 1 }
        hear(17, Pause.PHRASE_ENDS)
        until("the second phrase is recognized") { engine.asked.size == 2 }
        // Its draft waits by now. And after the end the writer needs a moment to stop.
        Thread.sleep(20)
        finish()
        Thread.sleep(50)
        assertEquals(listOf("16 s"), engine.shown)
    }

    @Test
    fun onlyTheNewestDraftIsWrittenAfterALongOne() {
        val first = CompletableDeferred<Unit>()
        engine.draftWaitsFor = first
        hear(16, Pause.PHRASE_ENDS)
        until("the first is being written") { engine.shown.size == 1 }
        hear(17, Pause.PHRASE_ENDS)
        hear(18, Pause.PHRASE_ENDS)
        hear(5, Pause.MAY_BE_THE_END)
        until("everything is recognized") { engine.asked.size == 4 }
        engine.draftWaitsFor = null
        Thread.sleep(20)
        first.complete(Unit)
        until("the newest") { engine.shown.size == 2 }
        assertEquals(listOf("16 s", "16 s 17 s 18 s 5 s"), engine.shown)
    }

    @Test
    fun nothingGoesOnForARecordingThatIsThrownAway() {
        engine.waitsFor = CompletableDeferred()
        hear(16, Pause.PHRASE_ENDS)
        until("the phrase runs") { engine.asked.size == 1 }
        hear(5, Pause.MAY_BE_THE_END)
        stream.cancel()
        assertEquals("the phrase and what waits behind it", 2, engine.calledOff.size)
        engine.waitsFor!!.complete(Unit)
        hear(5, Pause.MAY_BE_THE_END)
        assertEquals(1, engine.asked.size)
        assertTrue(isClosed)
    }

    /** The pause became the end of a phrase while the engine was still at it. */
    @Test
    fun earlyWorkThatBecameAPhraseIsCalledOffToo() {
        engine.waitsFor = CompletableDeferred()
        hear(17, Pause.MAY_BE_THE_END)
        until("it runs") { engine.asked.size == 1 }
        hear(1, Pause.PHRASE_ENDS, about = 16)
        assertTrue("it is needed", engine.calledOff.isEmpty())
        stream.cancel()
        assertEquals("what runs, and the phrase", 2, engine.calledOff.size)
    }

    @Test
    fun pausesAreHeardAgainWhileTheRecordingGoesOn() {
        val pauses = Pauses()
        stream = stream(pauses = pauses)
        hear(16, Pause.PHRASE_ENDS)
        until("the phrase, and its pause") { pauses.answers.size == 1 }
        hear(5, Pause.MAY_BE_THE_END)
        until("the end, and its pause") { pauses.answers.size == 2 }
        val streamed = finish()
        assertEquals(listOf(Triple(0, 16, true), Triple(16, 5, false)), pauses.pieces)
        assertEquals(listOf(16 * RATE, RATE, 5 * RATE, RATE), engine.asked)
        assertEquals("a second listen brings no words", listOf("16 s"), streamed.texts)
        assertEquals(pauses, streamed.pauses)
        assertFalse("whoever has the words closes it", pauses.isClosed)
    }

    @Test
    fun theEndDoesNotWaitForAPauseAndThePauseIsNotLost() {
        val pauses = Pauses()
        stream = stream(pauses = pauses)
        hear(16, Pause.PHRASE_ENDS)
        until("the phrase") { pauses.pieces.size == 1 && pauses.answers.size == 1 }
        engine.waitsFor = CompletableDeferred()
        hear(17, Pause.PHRASE_ENDS)
        until("the second phrase runs") { engine.asked.size == 3 }
        val phrase = engine.waitsFor!!
        engine.waitsFor = CompletableDeferred()
        phrase.complete(Unit)
        until("its pause runs") { engine.asked.size == 4 }
        val end = scope.async { stream.finish() }
        until("it is called off") { engine.calledOff.size == 1 }
        engine.waitsFor!!.complete(Unit)
        val streamed = runBlocking { withTimeout(10_000) { end.await() } }
        assertEquals(listOf("16 s", "17 s"), streamed.texts)
        assertFalse(streamed.failed)
        assertEquals("it is still to be heard", 1, pauses.waiting.size)
    }

    @Test
    fun whatWasSaidComesBeforeAPause() {
        val pauses = Pauses()
        stream = stream(pauses = pauses)
        engine.waitsFor = CompletableDeferred()
        hear(16, Pause.PHRASE_ENDS)
        until("the first runs") { engine.asked.size == 1 }
        hear(17, Pause.PHRASE_ENDS)
        engine.waitsFor!!.complete(Unit)
        until("both pauses") { pauses.answers.size == 2 }
        assertEquals(listOf(16 * RATE, 17 * RATE, RATE, RATE), engine.asked)
    }

    @Test
    fun aRecordingThatIsThrownAwayForgetsItsPauses() {
        val pauses = Pauses()
        stream = stream(pauses = pauses)
        stream.cancel()
        assertTrue(pauses.isClosed)
    }

    private companion object {
        const val RATE = WavFile.SAMPLE_RATE
    }
}
