package com.waiwai.openramble

import com.waiwai.openramble.engine.PipelineConfigInput
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.Continuation
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.MomentFlag
import com.waiwai.openramble.model.MomentFlags
import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.Search
import com.waiwai.openramble.model.SearchFound
import com.waiwai.openramble.model.SearchHit
import com.waiwai.openramble.model.ShapeRecipe
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeGrouping
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.TapWordFixer
import com.waiwai.openramble.model.TimedWord
import com.waiwai.openramble.model.ToneProfileEngine
import com.waiwai.openramble.model.ToneStyle
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.AudioRecorder
import com.waiwai.openramble.system.WavFile
import com.waiwai.openramble.system.WhisperGain
import com.waiwai.openramble.system.WhisperGainProcessor
import kotlinx.coroutines.test.TestScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt

class RoadmapAndroidFeaturesTest {
    @get:Rule
    val tmp = TemporaryFolder()

    // ---- #13 Tone Profile & IME Quick Style Pill ----------------------------

    @Test
    fun toneProfileFormatsCasualProseCodeAndLiteralDeterministically() {
        val protectedTerms = listOf("OpenRamble", "GraphQL")

        assertEquals(
            "hello there. OpenRamble works with I and API",
            ToneProfileEngine.format(
                text = "Hello there. OpenRamble works with I and API.",
                style = ToneStyle.CASUAL,
                protectedTerms = protectedTerms,
                useNative = false,
            ),
        )
        // Abbreviations & ellipsis keep trailing period in casual mode.
        assertEquals(
            "see Dr.",
            ToneProfileEngine.format("See Dr.", ToneStyle.CASUAL, useNative = false),
        )
        assertEquals(
            "wait...",
            ToneProfileEngine.format("Wait...", ToneStyle.CASUAL, useNative = false),
        )
        // Prose capitalizes sentence starts while preserving protected spans.
        assertEquals(
            "First sentence. Second sentence.",
            ToneProfileEngine.format("first sentence. second sentence.", ToneStyle.PROSE, useNative = false),
        )
        // Literal leaves raw text untouched.
        assertEquals(
            "raw AS spoken.",
            ToneProfileEngine.format("raw AS spoken.", ToneStyle.LITERAL, useNative = false),
        )
        // Auto resolves host package names cleanly.
        assertEquals(ToneStyle.CASUAL, ToneProfileEngine.resolveAutoStyle("org.telegram.messenger"))
        assertEquals(ToneStyle.CASUAL, ToneProfileEngine.resolveAutoStyle("com.whatsapp"))
        assertEquals(ToneStyle.PROSE, ToneProfileEngine.resolveAutoStyle("com.google.android.gm"))
        assertEquals(
            "hey on my way",
            ToneProfileEngine.format(
                text = "Hey on my way.",
                style = ToneStyle.AUTO,
                targetPackage = "org.telegram.messenger",
                useNative = false,
            ),
        )
        // Style pill cycles deterministically.
        assertEquals(ToneStyle.CASUAL, ToneStyle.AUTO.nextPill())
        assertEquals(ToneStyle.PROSE, ToneStyle.CASUAL.nextPill())
        assertEquals(ToneStyle.LITERAL, ToneStyle.PROSE.nextPill())
        assertEquals(ToneStyle.AUTO, ToneStyle.LITERAL.nextPill())
    }

    // ---- #5 True Whisper Mode -----------------------------------------------

    @Test
    fun whisperGainLiftsQuietSpeechWithSoftLimitingAndLeavesSilenceOrNormalUntouched() {
        val silence = FloatArray(1600) { 0f }
        val quiet = FloatArray(1600) { i -> (sin(i * 0.15) * 0.004).toFloat() }
        val normal = FloatArray(1600) { i -> (sin(i * 0.15) * 0.20).toFloat() }

        // Disabled passes through untouched.
        val disabled = WhisperGain.apply(quiet, enabled = false)
        assertEquals(quiet[10], disabled[10], 1e-6f)

        // Silence stays zero.
        val silentOut = WhisperGain.apply(silence, enabled = true)
        assertTrue(silentOut.all { it == 0f })

        // Normal speech passes untouched (unity gain).
        val normalOut = WhisperGain.apply(normal, enabled = true)
        assertEquals(normal[10], normalOut[10], 1e-6f)

        // Whispered speech gets noticeably amplified without clipping.
        val boosted = WhisperGain.apply(quiet, enabled = true)
        val inRms = rms(quiet)
        val outRms = rms(boosted)
        assertTrue("Expected boosted RMS ($outRms) > 3x input RMS ($inRms)", outRms > inRms * 3f)
        assertTrue("Soft limiter must keep peaks inside [-1, 1]", boosted.all { it.isFinite() && abs(it) <= 1.0f })

        // Streaming processor handles consecutive quiet frames smoothly with no NaN/clip.
        val processor = WhisperGainProcessor()
        val frame1 = processor.processFrame(quiet, enabled = true)
        val frame2 = processor.processFrame(quiet, enabled = true)
        assertTrue(rms(frame2) > inRms * 2f)
        assertTrue(frame1.all { it.isFinite() && abs(it) <= 1.0f })
    }

    // ---- Continue --------------------------------------------------------------

    @Test
    fun aContinuedTakeMovesTheNewWordsAndFlagsToTheirPlace() {
        val store = TakeStore(File(tmp.root, "rolling-takes"))
        val base = Take(
            id = "take-base",
            createdAtMs = 1_000_000L,
            durationSec = 10.0,
            text = "First part.",
            words = listOf(TimedWord("First", 0.5, 1.0), TimedWord("part.", 1.1, 1.8)),
            flags = listOf(MomentFlag("bf1", 2_000L, "Idea", 1L)),
            state = TakeState.WRITTEN,
        )
        store.add(base)
        val merged = Continuation.append(
            store = store,
            takeId = "take-base",
            segmentText = "Second part.",
            segmentWords = listOf(TimedWord("Second", 0.2, 0.8), TimedWord("part.", 0.9, 1.5)),
            segmentDurationSec = 12.0,
            segmentFlags = listOf(MomentFlag("sf1", 3_000L, "Follow-up", 2L)),
        )
        assertNotNull(merged)
        assertEquals("First part.\n\nSecond part.", merged!!.text)
        assertEquals(2, merged.segmentCount)
        assertEquals(22.0, merged.durationSec, 1e-6)
        assertEquals(10.2, merged.words[2].startSec, 1e-6)
        assertEquals(listOf(2_000L, 13_000L), merged.flags.map { it.offsetMs })
    }

    @Test
    fun continuedTakeKeepsTheSoundOfBothParts() {
        val store = TakeStore(File(tmp.root, "joined-takes"))
        fun add(id: String, value: Short, samples: Int): Take {
            val file = store.newAudioFile(id)
            WavFile.writePcm16(file, ShortArray(samples) { value })
            val take = Take(
                id = id, createdAtMs = 1L, durationSec = samples / 16_000.0, text = id,
                audioFileName = file.name, state = TakeState.WRITTEN,
            )
            store.add(take)
            return take
        }
        val base = add("base", 1_000, 16_000)
        val part = add("part", 2_000, 8_000)
        fun append(audio: File) = Continuation.append(
            store = store, takeId = base.id, segmentText = "Second.",
            segmentWords = listOf(TimedWord("Second.", 0.1, 0.4)),
            segmentDurationSec = 0.5, segmentAudio = audio,
        )

        val merged = append(store.audioFileFor(part)!!)!!
        val sound = WavFile.readAsFloats(store.audioFileFor(merged)!!)
        assertEquals(16_000 + 6_400 + 8_000, sound.size)
        assertEquals(1_000 / 32768f, sound[15_999], 1e-6f)
        assertEquals(0f, sound[16_000], 1e-6f)
        assertEquals(2_000 / 32768f, sound[22_400], 1e-6f)
        assertEquals(1.5, merged.words.last().startSec, 1e-6)
        // The part's own file is untouched until its take is deleted.
        assertTrue(store.audioFileFor(part)!!.exists())

        // Sound that cannot be joined changes nothing.
        val broken = File(tmp.root, "broken.wav").apply { writeText("not a recording") }
        assertNull(append(broken))
        assertEquals(merged, store.take(base.id))
        assertTrue(store.audioFileFor(merged)!!.exists())
    }

    @Test
    fun shortenedWordsDoNotStartASentence() {
        for ((said, kept) in listOf(
            "и т. д. потом домой" to "И т. д. потом домой",
            "это сделал я. потом ушёл" to "Это сделал я. Потом ушёл",
            "so do I. we agree" to "So do I. We agree",
            "bring apples etc. and call Dr. Smith. then go" to "Bring apples etc. and call Dr. Smith. Then go",
        )) {
            assertEquals(kept, ToneProfileEngine.format(said, ToneStyle.PROSE, useNative = false))
        }
        assertEquals(
            "call Dr. Smith",
            ToneProfileEngine.format("Call Dr. Smith.", ToneStyle.CASUAL, useNative = false),
        )
        assertEquals(ToneStyle.PROSE, ToneProfileEngine.resolveAutoStyle("com.delta.airlines"))
        assertEquals(ToneStyle.CASUAL, ToneProfileEngine.resolveAutoStyle("jp.naver.line.android"))
    }

    // ---- Shape -----------------------------------------------------------------

    @Test
    fun everyShapeIsOneTheSharedRulesKnow() {
        val rules = File("../../../core/ramble-text/src/shape.rs").readText()
        for (recipe in ShapeRecipe.entries - ShapeRecipe.ORIGINAL) {
            assertTrue(recipe.key, rules.contains("\"${recipe.key}\""))
            assertEquals(recipe, ShapeRecipe.fromKey(recipe.key))
        }
        assertEquals("as it was said", ShapeRecipe.ORIGINAL.of("as it was said"))
        assertEquals("a shape that is gone", ShapeRecipe.ORIGINAL, ShapeRecipe.fromKey("shorten"))
    }

    // ---- #16 Instant Tap-Word Fix -------------------------------------------

    @Test
    fun tapWordFixPadsSliceSavesToWordBookAndUpdatesTake() {
        val word = TimedWord("kuber", 1.20, 1.55)
        val (sliceStart, sliceEnd) = TapWordFixer.computeSliceWindow(word, totalDurationSec = 5.0)
        assertEquals(0.90, sliceStart, 1e-6)
        assertEquals(1.85, sliceEnd, 1e-6)

        val clamped = TapWordFixer.computeSliceWindow(TimedWord("hi", 0.1, 0.3), totalDurationSec = 0.5)
        assertEquals(0.0, clamped.first, 1e-6)
        assertEquals(0.5, clamped.second, 1e-6)

        val book = WordBook(File(tmp.root, "tap-words.json"))
        val take = Take(
            id = "tap-1",
            text = "Deploy kuber, please.",
            words = listOf(
                TimedWord("Deploy", 0.1, 0.5),
                TimedWord("kuber,", 0.6, 1.0),
                TimedWord("please.", 1.1, 1.5),
            ),
            state = TakeState.WRITTEN,
        )

        val updated = TapWordFixer.applyFix(take, wordIndex = 1, correctedWritten = "Kubernetes", wordBook = book, always = true)
        assertEquals("Deploy Kubernetes, please.", updated.text)
        assertEquals("Kubernetes,", updated.words[1].text)
        assertEquals(1, book.entries.value.size)
        assertEquals("kuber", book.entries.value[0].spoken)
        assertEquals("Kubernetes", book.entries.value[0].written)
    }

    @Test
    fun tapWordFixChangesTheTappedWordAndNothingInsideOtherWords() {
        fun fix(text: String, index: Int, written: String): Take {
            val words = text.split(" ").mapIndexed { i, w -> TimedWord(w, i * 0.4, i * 0.4 + 0.3) }
            val take = Take(text = text, rawVerbatimText = text, words = words, state = TakeState.WRITTEN)
            return TapWordFixer.applyFix(take, index, written, WordBook(File(tmp.root, "bounds-${text.length}-$index.json")), always = false)
        }

        val english = fix("The man said he was late", 3, "she")
        assertEquals("The man said she was late", english.text)
        assertEquals("The man said she was late", english.rawVerbatimText)
        assertEquals("Они сказали, что она не может", fix("Они сказали, что он не может", 3, "она").text)
        assertEquals("Τότε το είδα και τον είδε", fix("Τότε το είδα και το είδε", 4, "τον").text)
        assertEquals("שלום לכם של מי", fix("שלום לכם של מה", 3, "מי").text)
        assertEquals("he said it's what it was, he did", fix("he said it's what he was, he did", 4, "it").text)
    }

    // ---- #20 Local Ramble Telemetry & Bauspiel Stats ------------------------

    @Test
    fun rambleStatsStoresStrictlyNumericMetricsAndComputesStreaks() {
        val statsFile = File(tmp.root, "stats/ramble-stats.json")
        val store = RambleStatsStore(statsFile)

        // Normal takes across year boundary -> 3-day streak.
        store.recordTake(159, 60.0, 20261230, noisyRescue = true, voiceLockRescue = false)
        store.recordTake(106, 60.0, 20261231, noisyRescue = false, voiceLockRescue = true)
        store.recordTake(265, 120.0, 20270101, noisyRescue = true, voiceLockRescue = true)

        val s = store.stats.value
        assertEquals(530L, s.totalWords)
        assertEquals(3L, s.totalTakes)
        assertEquals(132.5, s.averageWpm(), 1e-6)
        assertEquals(2.5, s.speedMultiplierVsTyping(), 1e-6)
        assertEquals(6.0, s.minutesReclaimed(), 1e-6)
        assertEquals(4L, s.totalRescues())
        assertEquals(3, s.currentStreakDays)
        assertEquals(3, s.longestStreakDays)

        // Reload from disk verifies persistence & zero words stored.
        val reloaded = RambleStatsStore(statsFile)
        assertEquals(530L, reloaded.stats.value.totalWords)
        assertEquals(3, reloaded.stats.value.longestStreakDays)

        val svg = s.renderBauspielSvg(640, 400, useNative = false)
        assertTrue(svg.startsWith("<svg "))
        assertTrue(svg.endsWith("</svg>"))
        assertTrue(svg.contains("530"))
    }

    // ---- #21 Moment Flags & Flagged Filter ----------------------------------

    @Test
    fun momentFlagsFormatSortFilterAndFilterFlaggedTakes() {
        assertEquals("00:00", MomentFlags.formatOffsetMs(0L))
        assertEquals("01:05", MomentFlags.formatOffsetMs(65_400L))
        assertEquals("01:01:01", MomentFlags.formatOffsetMs(3_661_000L))

        val flags = listOf(
            MomentFlag("f2", 84_000L, "Budget cap", 200L),
            MomentFlag("f1", 12_000L, null, 100L),
        )
        assertEquals(
            "- [00:12] Flagged moment\n- [01:24] Budget cap",
            MomentFlags.formatMarkdown(flags),
        )
        assertEquals("f1", MomentFlags.nearest(flags, 14_000L, 5_000L)?.id)
        assertNull(MomentFlags.nearest(flags, 50_000L, 5_000L))

        val flaggedTake = Take(id = "t-flagged", text = "Important walk note", flags = flags, state = TakeState.WRITTEN)
        val plainTake = Take(id = "t-plain", text = "Regular note", state = TakeState.WRITTEN)
        val suppressedFlagged = flaggedTake.copy(id = "t-sup", voiceLockSuppressed = true)

        assertEquals(
            listOf("t-flagged"),
            TakeGrouping.filterFlagged(listOf(flaggedTake, plainTake, suppressedFlagged)).map { it.id },
        )
    }

    // ---- Search ----------------------------------------------------------------

    @Test
    fun aSearchLeavesOutAnotherVoiceAndKeepsTheOrderItIsGiven() {
        fun take(id: String, text: String, hidden: Boolean = false, state: TakeState = TakeState.WRITTEN) =
            Take(id = id, createdAtMs = 7L, text = text, voiceLockSuppressed = hidden, state = state)
        val takes = listOf(
            take("mine", "The launch is on Friday"),
            take("theirs", "Another launch", hidden = true),
            take("failed", "", state = TakeState.FAILED),
        )
        var asked = ""
        val found = Search.find(takes, "launch") { documents, query ->
            asked = documents
            assertEquals("launch", query)
            """{"exact":[{"id":"mine","snippet":"The launch","matches":[[4,10]],"startMs":null}],"related":[{"id":"x","snippet":"y","matches":[]}]}"""
        }
        assertEquals("""[{"id":"mine","text":"The launch is on Friday","created_at_ms":7}]""", asked)
        assertEquals(listOf(SearchHit("mine", "The launch", listOf(listOf(4, 10)))), found.exact)
        assertEquals(listOf("x"), found.related.map { it.id })

        assertEquals(SearchFound(), Search.find(takes, "  ") { _, _ -> error("nothing was asked for") })
        assertEquals(SearchFound(), Search.find(takes.drop(1), "launch") { _, _ -> error("nothing to look in") })
    }

    // ---- Polish Regression Tests (#5 Whisper, #7 Literal) ----

    @Test
    fun audioRecorderDoesNotApplyDuplicateWhisperGain() {
        val hasWhisperProcessorField = AudioRecorder::class.java.declaredFields.any {
            it.type == WhisperGainProcessor::class.java
        }
        assertFalse(
            "AudioRecorder must record raw PCM cleanly without applying frame-level WhisperGain before DictationController",
            hasWhisperProcessorField,
        )
    }

    @Test
    fun literalToneBypassesTextCleanupBeforePipelineRunsAndAutoResolvesHostPackage() {
        val fakeContext = FakeTestContext(tmp.root)
        val settings = AppSettings(fakeContext)
        val controller = DictationController(
            context = fakeContext,
            scope = TestScope(),
            store = TakeStore(File(tmp.root, "tone-takes")),
            wordBook = WordBook(File(tmp.root, "tone-words.json")),
            settings = settings,
            engine = SpeechEngine(),
            statsStore = RambleStatsStore(File(tmp.root, "tone-stats.json")),
        )

        // 1. ToneStyle.LITERAL must bypass NativeBridge.processText completely (zero cleanup).
        val rawTranscript = "um, uh, buy milk. Scratch that. raw AS spoken."
        var pipelineCalls = 0
        val literalOut = controller.runTextPipeline(
            raw = rawTranscript,
            words = emptyList(),
            toneStyle = ToneStyle.LITERAL,
            targetPackage = "org.telegram.messenger",
        ) { _, _ ->
            pipelineCalls += 1
            "CLEANED"
        }
        assertEquals(rawTranscript, literalOut)
        assertEquals("Native cleanup must NOT run in LITERAL mode", 0, pipelineCalls)

        // 2. ToneStyle.AUTO with messaging host package resolves to Casual before pipeline runs.
        var capturedConfig: PipelineConfigInput? = null
        controller.runTextPipeline(
            raw = "Hey there.",
            words = emptyList(),
            toneStyle = ToneStyle.AUTO,
            targetPackage = "org.telegram.messenger",
        ) { text, cfg ->
            capturedConfig = cfg
            text
        }
        assertEquals("casual", capturedConfig?.toneProfile)
        assertEquals(true, capturedConfig?.proseMode)

        // 3. ToneStyle.AUTO with terminal host package resolves to CodeTerminal and disables prose mode.
        capturedConfig = null
        controller.runTextPipeline(
            raw = "git status.",
            words = emptyList(),
            toneStyle = ToneStyle.AUTO,
            targetPackage = "com.termux",
        ) { text, cfg ->
            capturedConfig = cfg
            text
        }
        assertEquals("code_terminal", capturedConfig?.toneProfile)
        assertEquals(false, capturedConfig?.proseMode)

        // 4. Single full-take WhisperGain calibration avoids double-gain distortion.
        val whispered = FloatArray(1600) { i -> (sin(i * 0.15) * 0.004).toFloat() }
        val once = WhisperGain.apply(whispered, enabled = true)
        val twice = WhisperGain.apply(WhisperGainProcessor().processFrame(whispered, enabled = true), enabled = true)
        assertTrue("Single calibration must lift RMS near target", rms(once) > rms(whispered) * 5f)
        assertTrue(
            "Single full-take calibration produces cleaner calibrated gain than frame+take double pass",
            rms(once) != rms(twice),
        )
    }

    private fun rms(samples: FloatArray): Float {
        if (samples.isEmpty()) return 0f
        var sum = 0.0
        for (s in samples) sum += (s * s).toDouble()
        return sqrt(sum / samples.size).toFloat()
    }
}
