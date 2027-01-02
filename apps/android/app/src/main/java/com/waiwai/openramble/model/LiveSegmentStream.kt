package com.waiwai.openramble.model

import com.waiwai.openramble.engine.Decision
import com.waiwai.openramble.engine.EngineWork
import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.engine.Pause
import com.waiwai.openramble.engine.RecognizeResult
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.coroutineContext

/** The short retry, then as much of the preceding piece as fits. Times stay on the new piece's clock. */
internal suspend fun recoverPiece(
    previous: String,
    from: Int,
    cut: Int,
    end: Int,
    read: suspend (Int, Int) -> FloatArray,
    hasSpeech: suspend (FloatArray, Int) -> Boolean,
    recognize: suspend (FloatArray) -> RecognizeResult,
): RecognizeResult? {
    fun key(word: String) = word.lowercase().filter { it.isLetterOrDigit() }.replace('ё', 'е')
    val rate = WavFile.SAMPLE_RATE
    val start = maxOf(from, end - 30 * rate).coerceAtMost(cut)
    val short = maxOf(start, cut - 2 * rate)
    val window = read(short, end)
    if (!hasSpeech(window, cut - short)) return null
    for (at in listOf(short, start).distinct()) {
        if (at == cut) continue
        coroutineContext.ensureActive()
        val result = recognize(if (at == short) window else read(at, end))
        coroutineContext.ensureActive()
        if (result.status != "ok") return result
        val boundary = (cut - at) * 1000L / rate
        val crossing = if (at < short && previous.isNotBlank()) {
            val index = result.words.indexOfLast { it.t0Ms < boundary && it.t1Ms > boundary }
            result.words.getOrNull(index)?.takeUnless {
                // It already ends the text: the same word, perhaps cut off, or
                // the one before a last word that was only half heard.
                val end = previous.trim().split(Regex("\\s+")).takeLast(3).map(::key)
                val word = key(it.text)
                val last = end.last()
                last == word ||
                    minOf(last.length, word.length) >= 3 && (last.startsWith(word) || word.startsWith(last)) ||
                    end.size == 3 && end[1] == word &&
                    end[0] == key(result.words.getOrNull(index - 1)?.text.orEmpty())
            }
        } else null
        val words = result.words.filter { it.t0Ms >= boundary || it === crossing }.map {
            it.copy(t0Ms = maxOf(0L, it.t0Ms - boundary), t1Ms = it.t1Ms - boundary)
        }
        val text = if (result.words.isEmpty()) {
            val left = previous.trim().split(Regex("\\s+")).map(::key)
            val tokens = result.text.trim().split(Regex("\\s+"))
            val right = tokens.map(::key)
            val shared = (minOf(left.size, right.size) downTo 1).firstOrNull {
                right[it - 1].isNotEmpty() && left.takeLast(it) == right.take(it)
            }
            if (shared == null) "" else tokens.drop(shared).joinToString(" ")
        } else {
            words.joinToString(" ") { it.text }
        }
        if (text.any { it.isLetterOrDigit() }) return result.copy(text = text, words = words)
        if (result.usedSpeakerConditioning) return null
    }
    return RecognizeResult("error")
}

/** The words of a recording that were recognized while it went on, a phrase at a time and in order. */
internal data class StreamedResult(
    val texts: List<String>,
    val words: List<List<NativeTimedWord>>,
    val sampleCounts: List<Int>,
    val conditioned: List<Boolean>,
    val failed: Boolean,
    /** The same, and after it what was recognized early. Only good when nobody spoke after that. */
    val withEarly: StreamedResult? = null,
    /** What was heard at its pauses until now. Whoever has the words closes it. */
    val pauses: ThinkingPauses? = null,
) {
    /** How much of the recording these words are from. */
    val samples: Int get() = sampleCounts.sum()

    fun plus(result: RecognizeResult, samples: Int) = copy(
        texts = texts + result.text.trim(),
        words = words.plusElement(result.words),
        sampleCounts = sampleCounts + samples,
        conditioned = conditioned + result.usedSpeakerConditioning,
    )

    suspend fun appendTo(
        totalSamples: Int,
        kept: Int,
        tailStart: Int,
        allText: StringBuilder,
        allWords: MutableList<NativeTimedWord>,
        retry: suspend (String, Int, Int, Int) -> RecognizeResult? = { _, _, _, _ -> null },
        recognizeTail: suspend () -> Boolean,
    ): Boolean {
        suspend fun appendSegment(index: Int, start: Long) {
            val cut = start.toInt()
            val recovered = if (index > 0 && texts[index].isBlank() &&
                conditioned.getOrNull(index) == false && conditioned.getOrNull(index - 1) == false
            ) {
                retry(texts[index - 1], cut - sampleCounts[index - 1], cut, cut + sampleCounts[index])
            } else null
            check(recovered == null || recovered.status == "ok")
            val text = (recovered?.text ?: texts[index]).trim()
            if (text.isNotEmpty()) {
                if (allText.isNotEmpty()) allText.append(' ')
                allText.append(text)
            }
            val offset = start * 1000L / WavFile.SAMPLE_RATE
            for (word in recovered?.words ?: words[index]) {
                allWords.add(word.copy(t0Ms = word.t0Ms + offset, t1Ms = word.t1Ms + offset))
            }
        }

        var offset = 0L
        for (i in 0 until kept) {
            appendSegment(i, offset)
            offset += sampleCounts[i]
        }
        val beforeTail = allText.length
        val wordCount = allWords.size
        val hasTail = tailStart < totalSamples
        val tailConditioned = !hasTail || recognizeTail()
        // Only a folded-back piece can be overwritten by a blank retry.
        // A filtered blank may intentionally exclude a different voice.
        if (hasTail && kept == texts.lastIndex && allText.length == beforeTail &&
            !tailConditioned && conditioned.getOrNull(kept) == false && texts[kept].isNotBlank()
        ) {
            allWords.subList(wordCount, allWords.size).clear()
            appendSegment(kept, offset)
        }
        val keptConditioned = kept == 0 ||
            (conditioned.size == sampleCounts.size && (0 until kept).all { conditioned[it] })
        return (kept > 0 || hasTail) && keptConditioned && tailConditioned
    }

    companion object {
        /**
         * A shorter ending is recognized together with the phrase before it: one of 2.76 s can come out blank
         * without it.
         */
        const val SHORTEST_ENDING = 3 * WavFile.SAMPLE_RATE

        val NOTHING = StreamedResult(emptyList(), emptyList(), emptyList(), emptyList(), failed = false)
    }
}

/**
 * Recognizes a recording while it goes on, one thing after the other and in the order it was said: every phrase that
 * a pause has ended, and at a shorter pause already what waits for its phrase, because the recording may end there.
 * When it does, its words are there or nearly. When the person speaks on, that early work is called off at once, and
 * nothing of it is left.
 *
 * A phrase that fails ends all of this, and the recording is written as a whole. Early work that fails only means that
 * its words come after the end, as they would without it.
 */
internal class LiveSegmentStream(
    scope: CoroutineScope,
    private val engine: Engine,
    decide: (peak: Float, count: Int) -> Decision?,
    /** Nothing is decided any more. */
    private val close: () -> Unit,
    /** So many times as long as a draft took to write, nothing is written after it. A test takes the rest away. */
    private val restAfterDraft: Long = 4,
    /** Its pauses are heard again whenever there is nothing else to recognize. */
    private val pauses: ThinkingPauses? = null,
) {
    interface Engine {
        /** [samples] are the engine's own from now on. */
        suspend fun recognize(samples: FloatArray, work: EngineWork): RecognizeResult

        fun callOff(work: EngineWork)

        /** See [com.waiwai.openramble.engine.SpeechEngine.isQuietAfter]. */
        suspend fun isQuietAfter(samples: FloatArray, cut: Int): Boolean

        /** The preview is not to be waited for. It is not needed any more when the first phrase has ended. */
        fun makeRoom(forPhrase: Boolean)

        /** What has been said until now, for whoever looks. */
        suspend fun show(recognized: StreamedResult)
    }

    private sealed interface Waiting

    private class Phrase(val samples: FloatArray, val early: Early?) : Waiting

    private class Early(val samples: FloatArray, val begunAt: Long, cutBefore: Boolean) :
        EngineWork(cutBefore, cutAfter = true), Waiting {
        @Volatile
        var result: RecognizeResult? = null
    }

    private val lock = Any()
    private val phrases = PhraseBuffer(decide = decide)
    private val queue = Channel<Waiting>(Channel.UNLIMITED)

    /** Whose work every phrase is. Only the first one has nothing before it. */
    @Volatile
    private var phraseWork = EngineWork(cutAfter = true)

    /** Whose work a second listen to a pause is. It ends with the recording. */
    private val pauseWork = EngineWork()

    /** How much waits to be recognized. */
    private val ahead = AtomicInteger()

    @Volatile
    private var early: Early? = null

    /** What is to be shown next: only the newest is worth it. */
    private val drafts = Channel<StreamedResult>(Channel.CONFLATED)

    /** What the engine works on now. */
    @Volatile
    private var running: EngineWork? = null

    @Volatile
    private var cancelled = false

    @Volatile
    private var failed = false

    // Only the thread that hears touches these three.
    private var hasPhrase = false
    private var heard = 0L
    private var inVain = 0L

    // And only the worker this one, until it is done.
    private var recognized = StreamedResult.NOTHING

    private val worker: Job = scope.launch(Dispatchers.Default) {
        for (next in queue) {
            ahead.decrementAndGet()
            if (cancelled || failed) continue
            when (next) {
                is Early -> recognizeEarly(next)
                is Phrase -> recognizePhrase(next)
            }
            pauses?.listen({ !cancelled && !pauseWork.isOver && ahead.get() == 0 }) { recognize(it, pauseWork) }
        }
    }

    /**
     * A draft is written out from everything that was said, and an hour of it takes a phone a second. So neither the
     * next phrase nor the end of the recording waits for it, and it takes a fifth of the time at most.
     */
    private val writer: Job = scope.launch(Dispatchers.Default) {
        for (words in drafts) {
            val began = System.nanoTime()
            runCatching { engine.show(words) }
            // A draft that was written in no time leaves no rest, and a rest of nothing does not notice the end.
            ensureActive()
            delay((System.nanoTime() - began) / 1_000_000 * restAfterDraft)
        }
    }

    /** Everything that was said is recognized, or is being recognized now: a preview has nothing to add to it. */
    val isAhead: Boolean get() = early != null

    fun onFrame(frame: FloatArray) {
        if (cancelled || failed || frame.isEmpty()) return
        heard += frame.size
        val waited = synchronized(lock) {
            phrases.add(frame).also { if (phrases.isGivenUp) failed = true }
        } ?: return
        when (waited.pause) {
            Pause.PHRASE_ENDS -> {
                val before = early.also { early = null }
                if (!hasPhrase) engine.makeRoom(forPhrase = true)
                hasPhrase = true
                enqueue(Phrase(waited.samples, before))
            }
            Pause.MAY_BE_THE_END -> if (isWorthIt(waited.samples.size)) {
                val work = Early(waited.samples, begunAt = heard, cutBefore = hasPhrase)
                early = work
                engine.makeRoom(forPhrase = false)
                enqueue(work)
            }
            Pause.GOES_ON -> early?.let {
                early = null
                engine.callOff(it)
                if (it.result == null) inVain += heard - it.begunAt
            }
        }
    }

    private fun enqueue(next: Waiting) {
        ahead.incrementAndGet()
        queue.trySend(next)
    }

    /**
     * Nobody knows which pause is the last one, so some work is in vain. It ends with its pause, so a slow phone loses
     * no more by it than a quick one, and gains as much when the recording does end. But a person who often stops to
     * think would pay for every pause with battery: no more than a tenth of the recording is spent like that.
     */
    private fun isWorthIt(samples: Int): Boolean =
        inVain * 10 <= heard && (!hasPhrase || samples >= StreamedResult.SHORTEST_ENDING)

    private suspend fun recognizeEarly(work: Early) {
        if (work.isOver) return
        // Without words it is as good as nothing: the end is heard again as it always was.
        val result = recognize(work.samples, work)?.takeIf { it.text.isNotBlank() } ?: return
        work.result = result
        if (work.isOver) return
        drafts.trySend(recognized.plus(result, work.samples.size))
        runCatching { pauses?.hear(result.words, work.samples, recognized.samples, isKept = false) }
    }

    /** The pause it ends with is often known from early work already, only not that it is so long. */
    private suspend fun recognizePhrase(phrase: Phrase) {
        val before = phrase.early?.let { early ->
            early.result?.takeIf { runCatching { engine.isQuietAfter(phrase.samples, early.samples.size) }.getOrDefault(false) }
        }
        val result = before ?: recognize(phrase.samples, phraseWork)
        if (result == null) {
            failed = true
            return
        }
        val base = recognized.samples
        if (base == 0) phraseWork = EngineWork(cutBefore = true, cutAfter = true)
        recognized = recognized.plus(result, phrase.samples.size)
        drafts.trySend(recognized)
        runCatching { pauses?.hear(result.words, phrase.samples, base, isKept = true) }
    }

    private suspend fun recognize(samples: FloatArray, work: EngineWork): RecognizeResult? {
        running = work
        if (cancelled) return null
        return runCatching { engine.recognize(samples, work) }.getOrNull()?.takeIf { it.status == "ok" }
    }

    /**
     * The microphone is closed. Waits for everything that was said, also for early work that runs: it is ahead of
     * anything that could begin now, and what was not the end has been called off.
     */
    suspend fun finish(): StreamedResult {
        writer.cancel()
        queue.close()
        // The words are waited for, and a pause is not. What is left of them is heard with the end.
        pauseWork.isOver = true
        if (running === pauseWork) engine.callOff(pauseWork)
        worker.join()
        synchronized(lock) { close() }
        val last = early
        return recognized.copy(
            failed = failed || cancelled,
            withEarly = last?.result?.let { recognized.plus(it, last.samples.size) },
            pauses = pauses,
        )
    }

    /** Nobody needs the words any more. */
    fun cancel() {
        cancelled = true
        queue.close()
        worker.cancel()
        writer.cancel()
        // Early work can have become a phrase meanwhile, and still run.
        setOfNotNull(running, early, phraseWork).forEach(engine::callOff)
        pauses?.close()
        synchronized(lock) { close() }
    }
}
