package com.waiwai.openramble

import android.content.ContextWrapper
import android.content.SharedPreferences
import com.waiwai.openramble.engine.PipelineConfigInput
import com.waiwai.openramble.engine.SpeechEngine
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.ContinuityPackException
import com.waiwai.openramble.model.ContinuityPackStore
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.GhostModeController
import com.waiwai.openramble.model.GhostSessionBuffer
import com.waiwai.openramble.model.LocalRambleRecall
import com.waiwai.openramble.model.MarkdownVaultExporter
import com.waiwai.openramble.model.MomentFlag
import com.waiwai.openramble.model.MomentFlags
import com.waiwai.openramble.model.PauseTracker
import com.waiwai.openramble.model.PersistencePreferences
import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.RollingError
import com.waiwai.openramble.model.RollingRamble
import com.waiwai.openramble.model.RollingRambleManager
import com.waiwai.openramble.model.RollingSegment
import com.waiwai.openramble.model.ShapeItFormatter
import com.waiwai.openramble.model.ShapeRecipe
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeGrouping
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.TapWordFixer
import com.waiwai.openramble.model.TimedWord
import com.waiwai.openramble.model.ToneProfileEngine
import com.waiwai.openramble.model.ToneStyle
import com.waiwai.openramble.model.VaultMode
import com.waiwai.openramble.model.VaultTakeMetadata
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
import org.junit.Assert.fail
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

    // ---- #2 & #8 Infinite Pause + Rolling Ramble ('Continue') ---------------

    @Test
    fun infinitePauseExcludesPausedIntervalsAndRollingRambleContinuesWithin45Minutes() {
        val tracker = PauseTracker("ramble-1")
        tracker.start(10_000L)
        assertTrue(tracker.isRecording)
        assertEquals(15_000L, tracker.activeElapsedMs(25_000L))

        assertTrue(tracker.pause(30_000L)) // active 20s
        assertTrue(tracker.isPaused)
        assertEquals(20_000L, tracker.activeElapsedMs(50_000L))
        assertEquals(20_000L, tracker.pausedElapsedMs(50_000L))

        assertTrue(tracker.resume(55_000L)) // paused 25s
        assertTrue(tracker.isRecording)
        val cp = tracker.checkpoint("Halfway draft", 65_000L)
        assertEquals(30_000L, cp.activeElapsedMs)
        assertEquals(1, cp.pauseCount)

        val finalActive = tracker.finish(85_000L) // +20s => 50s active
        assertEquals(50_000L, finalActive)
        assertEquals(25_000L, tracker.pausedElapsedMs(200_000L))

        // Rolling Ramble immutable clip append within 45 minutes.
        val s1 = RollingSegment(
            segmentId = "seg-1",
            recordedAtMs = 1_000_000L,
            durationSec = 30.0,
            text = "First thought.",
            audioFileName = "seg-1.wav",
            flags = listOf(MomentFlag("f1", 5_000L, "Start", 1L)),
        )
        val ramble = RollingRamble.start("ramble-42", s1)
        assertTrue(ramble.canContinue(1_000_000L + 44L * 60_000L))
        assertTrue(ramble.canContinue(1_000_000L + 45L * 60_000L))
        assertFalse(ramble.canContinue(1_000_000L + 45L * 60_000L + 1L))

        val s2 = RollingSegment(
            segmentId = "seg-2",
            recordedAtMs = 1_000_000L + 20L * 60_000L,
            durationSec = 45.0,
            text = "Second thought.",
            audioFileName = "seg-2.wav",
            flags = listOf(MomentFlag("f2", 10_000L, "Decision", 2L)),
        )
        assertNull(ramble.appendSegment(s2))
        assertEquals(2, ramble.segments.size)
        assertEquals(s1, ramble.segments[0]) // immutable!
        assertEquals("First thought.\n\nSecond thought.", ramble.mergedTranscript())
        assertEquals(75.0, ramble.totalDurationSec(), 1e-6)
        val mergedFlags = ramble.mergedFlags()
        assertEquals(listOf(5_000L, 40_000L), mergedFlags.map { it.offsetMs })

        // Error cases: duplicate ID, expired window, non-monotonic.
        assertEquals(RollingError.DUPLICATE_SEGMENT, ramble.appendSegment(s2))
        assertEquals(
            RollingError.WINDOW_EXPIRED,
            ramble.appendSegment(s2.copy(segmentId = "seg-late", recordedAtMs = s2.recordedAtMs + 46L * 60_000L)),
        )
        assertEquals(
            RollingError.NON_MONOTONIC_TIMESTAMP,
            ramble.appendSegment(s2.copy(segmentId = "seg-old", recordedAtMs = 500_000L)),
        )

        // Store-level continuation rebases timed words and flags onto existing Take.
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
        val merged = RollingRambleManager.appendSegmentToTake(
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
        fun append(audio: File) = RollingRambleManager.appendSegmentToTake(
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

    // ---- #9 Two-Layer 'Shape It' Recipes ------------------------------------

    @Test
    fun shapeItRecipesFormatLocallyWithoutMutatingCleanVerbatim() {
        val raw = "We shipped local recall today. We need to send the build notes to the team. Please check the Android APK size before Friday. Remember to archive the benchmark report."

        assertEquals(raw, ShapeItFormatter.apply(raw, ShapeRecipe.ORIGINAL))

        val bullets = ShapeItFormatter.apply(raw, ShapeRecipe.BULLETS)
        assertTrue(bullets.lines().all { it.startsWith("- ") })
        assertEquals(4, bullets.lines().size)

        val actions = ShapeItFormatter.apply(raw, ShapeRecipe.ACTION_ITEMS)
        assertTrue(actions.lines().all { it.startsWith("- [ ] ") })
        assertTrue(actions.contains("Send the build notes"))
        assertTrue(actions.contains("Check the Android APK size"))

        val email = ShapeItFormatter.apply(raw, ShapeRecipe.EMAIL)
        assertTrue(email.startsWith("Subject: "))
        assertTrue(email.contains("Hi,"))
        assertTrue(email.contains("Best,"))

        val spec = ShapeItFormatter.apply(raw, ShapeRecipe.SPEC)
        assertTrue(spec.contains("## Summary"))
        assertTrue(spec.contains("## Details"))
        assertTrue(spec.contains("## Next Steps"))

        val shorter = ShapeItFormatter.apply(raw, ShapeRecipe.SHORTEN)
        assertTrue("Shortened text must be shorter than original", shorter.length < raw.length)

        val post = ShapeItFormatter.apply(raw, ShapeRecipe.POST)
        assertTrue(post.contains("\n\n"))

        // Clean verbatim remains untouched on Take.
        val take = Take(text = raw, state = TakeState.WRITTEN)
        assertEquals(raw, take.cleanVerbatimText())
    }

    // ---- #11 Local Markdown / Obsidian Vault Auto-Drop ----------------------

    @Test
    fun markdownVaultExporterSanitizesWritesBothModesAndSkipsInGhostMode() {
        val meta1 = VaultTakeMetadata(
            id = "../unsafe/take_01",
            timestampUnixSecs = 1_797_863_405L, // 2026-12-21 14:30:05 UTC
            durationSecs = 42.5,
            language = "en",
            mode = "prose",
            tags = listOf("product", "roadmap"),
            flags = listOf(MomentFlag("f1", 15_000L, "Key quote", 1L)),
            speakerLabels = listOf("Mik"),
            audioFileName = "take-01.wav",
        )
        val meta2 = meta1.copy(id = "take_02", timestampUnixSecs = 1_797_863_525L) // +2 min

        assertEquals("2026-12-21_143005_unsafe_take_01.md", MarkdownVaultExporter.takeFileName(meta1))
        assertEquals("2026-12-21.md", MarkdownVaultExporter.dailyLogFileName(meta1))

        val perTakeDir = File(tmp.root, "vault-per-take")
        val exported = MarkdownVaultExporter.exportToDirectory(
            directory = perTakeDir,
            meta = meta1,
            transcript = "Ship local recall this week.",
            mode = VaultMode.ONE_FILE_PER_TAKE,
            ghostModeActive = false,
            useNative = false,
        )
        assertNotNull(exported)
        val content = exported!!.readText()
        assertTrue(content.startsWith("---\n"))
        assertTrue(content.contains("date: \"2026-12-21\""))
        assertTrue(content.contains("duration_seconds: 42.5"))
        assertTrue(content.contains("Ship local recall this week."))
        assertTrue(content.contains("- [00:15] Key quote"))
        assertTrue(content.contains("![[take-01.wav]]"))

        val dailyDir = File(tmp.root, "vault-daily")
        val d1 = MarkdownVaultExporter.exportToDirectory(
            dailyDir, meta1, "Morning thought.", VaultMode.DAILY_VOICE_LOG, ghostModeActive = false, useNative = false,
        )
        val d2 = MarkdownVaultExporter.exportToDirectory(
            dailyDir, meta2, "Follow-up thought.", VaultMode.DAILY_VOICE_LOG, ghostModeActive = false, useNative = false,
        )
        assertEquals(d1, d2)
        val dailyContent = d1!!.readText()
        assertTrue(dailyContent.contains("Morning thought."))
        assertTrue(dailyContent.contains("Follow-up thought."))
        assertTrue(dailyContent.contains("14:30:05"))
        assertTrue(dailyContent.contains("14:32:05"))

        // Ghost Mode writes zero bytes.
        val ghostDir = File(tmp.root, "vault-ghost")
        val skipped = MarkdownVaultExporter.exportToDirectory(
            ghostDir, meta1, "Secret note.", VaultMode.ONE_FILE_PER_TAKE, ghostModeActive = true, useNative = false,
        )
        assertNull(skipped)
        assertFalse(ghostDir.exists())
    }

    // ---- #10 Zero-Cloud Continuity Pack (.ramblepack) -----------------------

    @Test
    fun continuityPackSealsVerifiesDetectsTamperAndMergesIdempotently() {
        assertEquals(0xCBF43926L, ContinuityPackStore.crc32Ieee("123456789".toByteArray()))

        val sourceTakes = listOf(
            Take(
                id = "take-pack-1",
                createdAtMs = 1_797_863_405_000L,
                durationSec = 18.0,
                text = "Offline continuity works without cloud.",
                audioFileName = "take-pack-1.wav",
                flags = listOf(MomentFlag("pf1", 4_200L, "Zero cloud", 10L)),
                state = TakeState.WRITTEN,
            ),
        )
        val sourceBook = WordBook(File(tmp.root, "src-words.json")).apply {
            add("опенрамбл", "OpenRamble")
        }

        val sealed = ContinuityPackStore.exportPack(
            takes = sourceTakes,
            wordBook = sourceBook,
            sourceDeviceLabel = "Pixel",
            exportedAtUnixSecs = 1_797_863_405L,
            useNative = false,
        )
        val verified = ContinuityPackStore.verifyAndParse(sealed, useNative = false)
        assertEquals(ContinuityPackStore.FORMAT, verified.format)
        assertEquals(ContinuityPackStore.SCHEMA_VERSION, verified.schemaVersion)
        assertEquals(1, verified.payload.takes.size)
        assertEquals(1, verified.payload.wordbook.size)
        assertEquals(1, verified.payload.momentFlags.size)

        // Tampering MUST be rejected!
        val tampered = sealed.replace("Offline continuity", "Cloud continuity")
        try {
            ContinuityPackStore.verifyAndParse(tampered, useNative = false)
            fail("Expected ContinuityPackException for tampered .ramblepack")
        } catch (_: ContinuityPackException) {
            // Expected
        }

        // Idempotent merge into destination TakeStore + WordBook.
        val dstStore = TakeStore(File(tmp.root, "dst-takes"))
        val dstBook = WordBook(File(tmp.root, "dst-words.json"))
        val firstMerge = ContinuityPackStore.mergeInto(verified, dstStore, dstBook)
        assertEquals(1, firstMerge.addedTakes)
        assertEquals(1, firstMerge.addedWords)
        assertEquals(1, dstStore.take("take-pack-1")?.flags?.size)

        val secondMerge = ContinuityPackStore.mergeInto(verified, dstStore, dstBook)
        assertEquals(0, secondMerge.addedTakes)
        assertEquals(0, secondMerge.addedWords)
        assertEquals(1, dstStore.takes.value.size)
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

        val updated = TapWordFixer.applyFix(take, wordIndex = 1, correctedWritten = "Kubernetes", wordBook = book)
        assertEquals("Deploy Kubernetes, please.", updated.text)
        assertEquals("Kubernetes,", updated.words[1].text)
        assertEquals(1, book.entries.value.size)
        assertEquals("kuber", book.entries.value[0].spoken)
        assertEquals("Kubernetes", book.entries.value[0].written)
    }

    // ---- #20 Local Ramble Telemetry & Bauspiel Stats ------------------------

    @Test
    fun rambleStatsStoresStrictlyNumericMetricsComputesStreaksAndRespectsGhostMode() {
        val statsFile = File(tmp.root, "stats/ramble-stats.json")
        val store = RambleStatsStore(statsFile)

        // Ghost Mode records 0 bytes and 0 counts.
        store.recordTake(
            wordCount = 200,
            speakingSeconds = 60.0,
            dayYyyymmdd = 20261230,
            noisyRescue = true,
            voiceLockRescue = true,
            ghostModeActive = true,
        )
        assertEquals(0L, store.stats.value.totalWords)
        assertFalse(statsFile.exists())

        // Normal takes across year boundary -> 3-day streak.
        store.recordTake(159, 60.0, 20261230, noisyRescue = true, voiceLockRescue = false, ghostModeActive = false)
        store.recordTake(106, 60.0, 20261231, noisyRescue = false, voiceLockRescue = true, ghostModeActive = false)
        store.recordTake(265, 120.0, 20270101, noisyRescue = true, voiceLockRescue = true, ghostModeActive = false)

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

    // ---- #22 'Ask My Rambles' Local Semantic Recall -------------------------

    @Test
    fun localRecallFindsTimestampedCitationsMultilinguallyAndSkipsSuppressedTakes() {
        fun timed(startMs: Long, stepMs: Long, text: String): List<TimedWord> =
            text.split(Regex("\\s+")).mapIndexed { idx, w ->
                val t0 = startMs + idx * stepMs
                TimedWord(w, t0 / 1000.0, (t0 + stepMs - 20) / 1000.0)
            }

        val takes = listOf(
            Take(
                id = "meet-1",
                createdAtMs = 1_700_000_000_000L,
                text = "Good morning team. We decided to launch offline recall on Friday morning.",
                words = timed(0L, 400L, "Good morning team.") +
                    timed(72_000L, 400L, "We decided to launch offline recall on Friday morning."),
                state = TakeState.WRITTEN,
            ),
            Take(
                id = "ru-1",
                createdAtMs = 1_700_000_100_000L,
                text = "Мы утвердили бюджет на разработку локального распознавания речи без облака.",
                words = timed(30_000L, 350L, "Мы утвердили бюджет на разработку локального распознавания речи без облака."),
                state = TakeState.WRITTEN,
            ),
            Take(
                id = "hidden-1",
                createdAtMs = 1_700_000_200_000L,
                text = "Secret suppressed launch Friday morning.",
                voiceLockSuppressed = true,
                state = TakeState.WRITTEN,
            ),
        )

        val en = LocalRambleRecall.ask(takes, "When do we launch offline recall?", limit = 3, useNative = false)
        assertEquals(1, en.matchedDocuments)
        assertEquals("meet-1", en.citations.first().documentId)
        assertEquals("[01:12]", en.citations.first().timestampLabel)
        assertEquals(72_000L, en.citations.first().t0Ms)
        assertTrue(en.answer.contains("[01:12]"))

        // Russian inflected query
        val ru = LocalRambleRecall.ask(takes, "локальное распознавание бюджет", limit = 2, useNative = false)
        assertEquals("ru-1", ru.citations.first().documentId)
        assertEquals("[00:30]", ru.citations.first().timestampLabel)

        // Suppressed takes are never returned.
        val secret = LocalRambleRecall.ask(takes, "Secret suppressed", limit = 3, useNative = false)
        assertTrue(secret.citations.isEmpty())
    }

    // ---- #23 Ghost Mode 0-Byte Persistence ----------------------------------

    @Test
    fun ghostModeGuaranteesZeroDiskBytesAndWipesRamBuffer() {
        val ghost = GhostModeController()
        assertFalse(ghost.isActive.value)

        val allOnPrefs = PersistencePreferences(
            saveHistory = true,
            saveAudio = true,
            exportMarkdownVault = true,
            indexForRecall = true,
            recordNumericStats = true,
            saveRecoveryDraft = true,
        )

        val normalDecision = ghost.evaluate(allOnPrefs)
        assertFalse(normalDecision.isZeroTrace)
        assertTrue(normalDecision.writeHistory)
        assertTrue(normalDecision.writeMarkdownVault)
        assertTrue(normalDecision.updateWordStats)

        ghost.setActive(true)
        assertTrue(ghost.isActive.value)
        val ghostDecision = ghost.evaluate(allOnPrefs)
        assertTrue(ghostDecision.isZeroTrace)
        assertEquals(0L, ghostDecision.maxDiskBytes)
        assertFalse(ghostDecision.writeHistory)
        assertFalse(ghostDecision.writeAudioFile)
        assertFalse(ghostDecision.writeMarkdownVault)
        assertFalse(ghostDecision.indexForRecall)
        assertFalse(ghostDecision.updateWordStats)
        assertFalse(ghostDecision.retainDraftOnDisk)
        assertTrue(ghostDecision.ephemeralClipboardOnly)
        assertTrue(ghostDecision.allowsDiskWrite(0L))
        assertFalse(ghostDecision.allowsDiskWrite(1L))

        val ram = GhostSessionBuffer()
        ram.appendAudio(floatArrayOf(0.25f, -0.5f, 0.75f))
        ram.setTranscript("ephemeral thought")
        assertEquals(3, ram.audioSize)
        assertEquals("ephemeral thought", ram.transcript())
        assertFalse(ram.isWiped)

        ram.wipe()
        assertEquals(0, ram.audioSize)
        assertEquals("", ram.transcript())
        assertTrue(ram.isWiped)
    }

    // ---- Polish Regression Tests (#5 Whisper, #6 Ghost Continuation, #7 Literal) ----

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
    fun startContinuationPreservesGhostModeAndNeverStartsDiskRecording() {
        val fakeContext = FakeTestContext(tmp.root)
        val takesDir = File(tmp.root, "ghost-continuation-takes")
        val store = TakeStore(takesDir)
        val existing = Take(
            id = "existing-take-1",
            createdAtMs = 1_000_000L,
            durationSec = 5.0,
            text = "Initial take on disk.",
            state = TakeState.WRITTEN,
        )
        store.add(existing)
        val ghost = GhostModeController(initialEnabled = true)
        val controller = DictationController(
            context = fakeContext,
            scope = TestScope(),
            store = store,
            wordBook = WordBook(File(tmp.root, "ghost-words.json")),
            settings = AppSettings(fakeContext),
            engine = SpeechEngine(),
            statsStore = RambleStatsStore(File(tmp.root, "ghost-stats.json")),
            ghostMode = ghost,
        )

        val beforeFiles = takesDir.listFiles()?.map { it.name }?.toSet().orEmpty()
        val started = controller.startContinuation(existing.id)
        val afterFiles = takesDir.listFiles()?.map { it.name }?.toSet().orEmpty()

        assertFalse("startContinuation must be refused while Ghost Mode is active", started)
        assertTrue("Ghost Mode must remain active", controller.ghostMode.isActive.value)
        assertNull("continuingTakeId must stay null in Ghost Mode", controller.ui.value.continuingTakeId)
        assertNull(
            "startContinuation must refuse before reaching startRecording/engine check",
            controller.ui.value.notice,
        )
        assertEquals("Zero new files may be created while Ghost Mode is active", beforeFiles, afterFiles)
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
            ghostMode = GhostModeController(),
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

    private class FakeTestContext(private val root: File) : ContextWrapper(null) {
        private val prefs = InMemorySharedPreferences()

        override fun getFilesDir(): File = File(root, "files").apply { mkdirs() }
        override fun getCacheDir(): File = File(root, "cache").apply { mkdirs() }
        override fun getSharedPreferences(name: String?, mode: Int): SharedPreferences = prefs
    }

    private class InMemorySharedPreferences : SharedPreferences {
        private val data = LinkedHashMap<String, Any?>()

        override fun getAll(): MutableMap<String, *> = LinkedHashMap(data)
        override fun getString(key: String?, defValue: String?): String? = (data[key] as? String) ?: defValue
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            (data[key] as? MutableSet<String>) ?: defValues
        override fun getInt(key: String?, defValue: Int): Int = (data[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = (data[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = (data[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (data[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean = data.containsKey(key)
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = LinkedHashMap<String, Any?>()
            private var clearAll = false

            override fun putString(key: String?, value: String?) = apply { if (key != null) pending[key] = value }
            override fun putStringSet(key: String?, values: MutableSet<String>?) = apply { if (key != null) pending[key] = values }
            override fun putInt(key: String?, value: Int) = apply { if (key != null) pending[key] = value }
            override fun putLong(key: String?, value: Long) = apply { if (key != null) pending[key] = value }
            override fun putFloat(key: String?, value: Float) = apply { if (key != null) pending[key] = value }
            override fun putBoolean(key: String?, value: Boolean) = apply { if (key != null) pending[key] = value }
            override fun remove(key: String?) = apply { if (key != null) pending[key] = null }
            override fun clear() = apply { clearAll = true }
            override fun commit(): Boolean {
                apply()
                return true
            }
            override fun apply() {
                if (clearAll) data.clear()
                for ((k, v) in pending) {
                    if (v == null) data.remove(k) else data[k] = v
                }
            }
        }
    }

    private fun rms(samples: FloatArray): Float {
        if (samples.isEmpty()) return 0f
        var sum = 0.0
        for (s in samples) sum += (s * s).toDouble()
        return sqrt(sum / samples.size).toFloat()
    }
}
