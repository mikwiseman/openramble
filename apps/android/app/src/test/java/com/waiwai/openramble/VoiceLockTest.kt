package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeSpeakerEmbedder
import com.waiwai.openramble.model.VoiceEmbedder
import com.waiwai.openramble.model.VoiceLockAudioStats
import com.waiwai.openramble.model.VoiceLockController
import com.waiwai.openramble.model.VoiceLockDecision
import com.waiwai.openramble.model.VoiceLockEnrollResult
import com.waiwai.openramble.model.VoiceLockEnrollmentRejection
import com.waiwai.openramble.model.VoiceLockFilterMode
import com.waiwai.openramble.model.VoiceLockGate
import com.waiwai.openramble.model.VoiceLockKeepReason
import com.waiwai.openramble.model.VoiceLockMath
import com.waiwai.openramble.model.VoiceLockProfile
import com.waiwai.openramble.model.VoiceLockProfileStore
import com.waiwai.openramble.model.VoiceLockTimedWord
import com.waiwai.openramble.model.VoiceLockWordFilterConfig
import com.waiwai.openramble.model.VoiceLockWordFilterResult
import com.waiwai.openramble.model.VoiceSpeakerScan
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files
import kotlin.math.PI
import kotlin.math.sin
import kotlin.math.sqrt

class VoiceLockTest {
    private fun unitVector(dominant: Int, jitter: Float = 0f): FloatArray {
        val v = FloatArray(VoiceLockGate.EMBEDDING_DIMENSION) { jitter }
        v[dominant] = 1f
        return VoiceLockMath.l2Normalize(v)!!
    }

    private fun voicedSpeechSignal(
        durationSeconds: Double,
        amplitude: Float = 0.20f,
        fundamentalHz: Double = 160.0,
    ): FloatArray {
        val count = (durationSeconds * VoiceLockGate.SAMPLE_RATE).toInt()
        val twoPi = 2.0 * PI
        return FloatArray(count) { i ->
            val t = i.toDouble() / VoiceLockGate.SAMPLE_RATE.toDouble()
            val s = 0.75 * sin(twoPi * fundamentalHz * t) + 0.25 * sin(twoPi * fundamentalHz * 2.0 * t)
            amplitude * s.toFloat()
        }
    }

    private fun whisperLikeNoiseSignal(durationSeconds: Double, amplitude: Float = 0.08f): FloatArray {
        // Exact same deterministic LCG seed & filter as macOS VoiceLockTests.swift.
        val count = (durationSeconds * VoiceLockGate.SAMPLE_RATE).toInt()
        var state: Long = 0x1234_5678_9ABC_DEF0L
        var prev = 0f
        return FloatArray(count) {
            state = state * 6_364_136_223_846_793_005L + 1_442_695_040_888_963_407L
            val raw = (state ushr 32).toInt().toFloat() / Int.MAX_VALUE.toFloat()
            val highPassed = raw - 0.95f * prev
            prev = raw
            amplitude * highPassed
        }
    }

    private class PitchEmbedder : VoiceEmbedder {
        override val isAvailable: Boolean = true

        override fun embed(samples: FloatArray): FloatArray? {
            if (samples.size < 1_600) return null
            return classifySlice(samples)
        }

        override fun scan(samples: FloatArray, voiceprint: FloatArray): VoiceSpeakerScan? {
            val step = 1_280 // 80 ms
            if (samples.size < step || voiceprint.size != VoiceLockGate.EMBEDDING_DIMENSION) return null
            val nSteps = samples.size / step
            val curve = FloatArray(nSteps)
            var sum = 0f
            for (t in 0 until nSteps) {
                val slice = samples.copyOfRange(t * step, (t + 1) * step)
                val emb = classifySlice(slice)
                val sim = if (emb != null) VoiceLockMath.cosineSimilarity(emb, voiceprint) else 0f
                curve[t] = sim
                sum += sim
            }
            return VoiceSpeakerScan(wholeSimilarity = sum / nSteps.toFloat(), stepSimilarities = curve)
        }

        private fun classifySlice(samples: FloatArray): FloatArray? {
            if (samples.size < 800) return null
            var crossings = 0
            for (i in 1 until samples.size) {
                if ((samples[i - 1] >= 0f) != (samples[i] >= 0f)) crossings++
            }
            val estHz = (crossings.toDouble() / 2.0) / (samples.size.toDouble() / VoiceLockGate.SAMPLE_RATE.toDouble())
            val v = FloatArray(VoiceLockGate.EMBEDDING_DIMENSION)
            v[if (estHz < 220.0) 0 else 1] = 1f
            return v
        }
    }

    @Test
    fun analyzeAudioDistinguishesVoicedSpeechFromWhisperAndSilence() {
        val voiced = voicedSpeechSignal(2.0, amplitude = 0.20f)
        val voicedStats = VoiceLockGate.analyzeAudio(voiced)
        assertTrue(voicedStats.voicedSeconds > 1.5)
        assertTrue(voicedStats.rmsDBFS > -30.0)
        assertTrue(voicedStats.voicingRatio > 10.0)
        assertTrue(voicedStats.spectralFlatness < 0.20)

        val whisper = whisperLikeNoiseSignal(2.0, amplitude = 0.08f)
        val whisperStats = VoiceLockGate.analyzeAudio(whisper)
        assertTrue(whisperStats.voicedSeconds > 1.5)
        assertTrue(whisperStats.voicingRatio < VoiceLockGate.DEFAULT_WHISPER_VOICING_CEILING)
        assertTrue(whisperStats.spectralFlatness > VoiceLockGate.DEFAULT_WHISPER_FLATNESS_FLOOR)

        val silence = FloatArray(VoiceLockGate.SAMPLE_RATE * 2)
        val silenceStats = VoiceLockGate.analyzeAudio(silence)
        assertEquals(0.0, silenceStats.voicedSeconds, 0.001)
        assertTrue(silenceStats.rmsDBFS < VoiceLockGate.DEFAULT_QUIET_FLOOR_DBFS)
    }

    @Test
    fun autoEnrollmentAccumulatesTwelveSecondsAndRejectsUncleanTakes() {
        val gate = VoiceLockGate()
        val deviceUID = "builtin:1:"

        val shortStats = VoiceLockAudioStats(-22.0, 12.0, 0.05, 1.2)
        val quietStats = VoiceLockAudioStats(-52.0, 12.0, 0.05, 3.0)
        val whisperStats = VoiceLockAudioStats(-25.0, 0.4, 0.45, 3.0)
        val noisyFlatStats = VoiceLockAudioStats(-24.0, 3.2, 0.30, 3.0)
        val brightVoiceStats = VoiceLockAudioStats(-24.0, 2.5, 0.14, 3.0)
        val cleanStats = VoiceLockAudioStats(-22.0, 11.5, 0.06, 4.0)

        assertFalse(gate.isCleanEnrollmentCandidate(shortStats))
        assertFalse(gate.isCleanEnrollmentCandidate(quietStats))
        assertFalse(gate.isCleanEnrollmentCandidate(whisperStats))
        assertFalse(gate.isCleanEnrollmentCandidate(noisyFlatStats))
        assertTrue(gate.isCleanEnrollmentCandidate(brightVoiceStats))
        assertTrue(gate.isCleanEnrollmentCandidate(cleanStats))

        assertNull(gate.enroll(null, unitVector(0), shortStats, deviceUID))
        assertNull(gate.enroll(null, unitVector(0), whisperStats, deviceUID))
        assertNull(gate.enroll(null, floatArrayOf(1f, 0f, 0f), cleanStats, deviceUID))

        var profile: VoiceLockProfile? = null
        for (i in 0 until 3) {
            profile = gate.enroll(profile, unitVector(0, i * 0.01f), cleanStats, deviceUID, "2026-12-10T00:00:0${i}Z")
            assertNotNull(profile)
            if (i == 0) {
                // Inconsistent bystander utterance (< 0.40 cosine) must be rejected without poisoning.
                assertNull(gate.enroll(profile, unitVector(1), cleanStats, deviceUID, "2026-12-10T00:00:09Z"))
            }
            if (i < 2) assertFalse(profile!!.isReady)
        }

        val enrolled = profile!!
        assertTrue(enrolled.isReady)
        assertEquals(12.0, enrolled.enrolledSeconds, 0.001)
        assertEquals(3, enrolled.sampleCount)
        assertEquals(deviceUID, enrolled.enrolledDeviceUID)
        assertEquals(VoiceLockGate.EMBEDDING_DIMENSION, enrolled.embedding.size)

        val norm = sqrt(enrolled.embedding.fold(0f) { acc, v -> acc + v * v })
        assertEquals(1.0f, norm, 1e-4f)

        // Once ready on the same microphone, further takes do not drift the profile.
        val afterReady = gate.enroll(enrolled, unitVector(5), cleanStats, deviceUID, "2026-12-10T00:01:00Z")
        assertEquals(enrolled, afterReady)
    }

    @Test
    fun gateRejectsStrangerAndKeepsUserAndOverlapAtThetaZeroPointTwoZero() {
        val gate = VoiceLockGate()
        assertEquals(0.20f, gate.theta, 1e-6f)

        val deviceUID = "builtin:1:"
        val ready = VoiceLockProfile(
            embedding = unitVector(0).toList(),
            enrolledSeconds = 12.5,
            sampleCount = 4,
            enrolledDeviceUID = deviceUID,
            updatedAt = "2026-12-10T00:00:00Z",
        )
        val normal = VoiceLockAudioStats(-26.0, 9.0, 0.08, 2.5)

        val stranger = gate.evaluate(normal, 0.09f, 0.09f, deviceUID, ready)
        assertEquals(VoiceLockDecision.SuppressStranger(0.09f), stranger)
        assertFalse(stranger.shouldKeep)

        // Same-speaker clips >= 0.20 pass with 0% drops.
        for (sim in floatArrayOf(0.20f, 0.35f, 0.62f, 0.78f, 0.95f)) {
            val keep = gate.evaluate(normal, sim, sim, deviceUID, ready)
            assertEquals(VoiceLockDecision.Keep(VoiceLockKeepReason.SPEAKER_MATCHED), keep)
            assertTrue(keep.shouldKeep)
        }

        // Overlap take (whole < 0.20, active 2s sub-window >= 0.20) passes.
        val overlap = gate.evaluate(normal, 0.12f, 0.36f, deviceUID, ready)
        assertEquals(VoiceLockDecision.Keep(VoiceLockKeepReason.SPEAKER_MATCHED), overlap)
    }

    @Test
    fun allFailOpenSafetyGatesKeepSpeechEvenWithLowSimilarity() {
        val gate = VoiceLockGate()
        val phoneMic = "builtin:1:"
        val bluetoothMic = "bt-sco:7:AA:BB:CC"
        val ready = VoiceLockProfile(
            embedding = unitVector(0).toList(),
            enrolledSeconds = 14.0,
            sampleCount = 5,
            enrolledDeviceUID = phoneMic,
            updatedAt = "2026-12-10T00:00:00Z",
        )
        val normal = VoiceLockAudioStats(-25.0, 10.0, 0.07, 2.0)

        assertEquals(
            VoiceLockDecision.Keep(VoiceLockKeepReason.PROFILE_NOT_READY),
            gate.evaluate(normal, 0.01f, 0.01f, phoneMic, ready.copy(enrolledSeconds = 11.9)),
        )
        assertEquals(
            VoiceLockDecision.Keep(VoiceLockKeepReason.PROFILE_NOT_READY),
            gate.evaluate(normal, 0.01f, 0.01f, phoneMic, null),
        )
        assertEquals(
            VoiceLockDecision.Keep(VoiceLockKeepReason.TOO_SHORT),
            gate.evaluate(normal.copy(voicedSeconds = 0.44), 0.01f, 0.01f, phoneMic, ready),
        )
        assertEquals(
            VoiceLockDecision.Keep(VoiceLockKeepReason.TOO_QUIET),
            gate.evaluate(normal.copy(rmsDBFS = -78.5), 0.01f, 0.01f, phoneMic, ready),
        )
        assertEquals(
            VoiceLockDecision.Keep(VoiceLockKeepReason.WHISPER_PROFILE),
            gate.evaluate(VoiceLockAudioStats(-38.0, 0.60, 0.31, 2.2), 0.01f, 0.01f, phoneMic, ready),
        )
        assertEquals(
            VoiceLockDecision.Keep(VoiceLockKeepReason.MICROPHONE_CHANGED),
            gate.evaluate(normal, 0.01f, 0.01f, bluetoothMic, ready),
        )
        assertEquals(
            VoiceLockDecision.Keep(VoiceLockKeepReason.SIMILARITY_UNAVAILABLE),
            gate.evaluate(normal, null, null, phoneMic, ready),
        )
    }

    @Test
    fun controllerPersistsEnrollsGatesQuietAndMicChangeAndResetsInOneClick() {
        val tempDir = Files.createTempDirectory("voicelock-android-test").toFile()
        try {
            val profileFile = File(tempDir, "voice-lock-profile.json")
            val store = VoiceLockProfileStore(profileFile)
            val controller = VoiceLockController(store = store, embedder = PitchEmbedder())

            val userClip = voicedSpeechSignal(4.2, amplitude = 0.20f, fundamentalHz = 150.0)
            val quietUserClip = voicedSpeechSignal(2.5, amplitude = 0.008f, fundamentalHz = 150.0)
            val strangerClip = voicedSpeechSignal(2.5, amplitude = 0.20f, fundamentalHz = 290.0)

            // Silent auto-enrollment over first 12s.
            repeat(3) {
                val decision = controller.evaluateAndMaybeEnroll(true, userClip, "builtin:1:")
                assertEquals(VoiceLockDecision.Keep(VoiceLockKeepReason.PROFILE_NOT_READY), decision)
            }
            assertTrue(controller.profile.value?.isReady == true)
            assertTrue(profileFile.exists())
            assertTrue(profileFile.readText().contains("\"enrolledDeviceUID\""))

            // Same speaker (normal and amplitude-invariant quiet speech) passes.
            assertEquals(
                VoiceLockDecision.Keep(VoiceLockKeepReason.SPEAKER_MATCHED),
                controller.evaluateAndMaybeEnroll(true, userClip, "builtin:1:"),
            )
            assertEquals(
                VoiceLockDecision.Keep(VoiceLockKeepReason.SPEAKER_MATCHED),
                controller.evaluateAndMaybeEnroll(true, quietUserClip, "builtin:1:"),
            )

            // Stranger pause clip (< 0.20) is dropped.
            val stranger = controller.evaluateAndMaybeEnroll(true, strangerClip, "builtin:1:")
            assertTrue(stranger is VoiceLockDecision.SuppressStranger && stranger.score < 0.20f)

            // A different input needs explicit enrollment.
            assertEquals(
                VoiceLockDecision.Keep(VoiceLockKeepReason.MICROPHONE_CHANGED),
                controller.evaluateAndMaybeEnroll(true, strangerClip, "bt:2:"),
            )
            assertEquals("builtin:1:", controller.profile.value?.enrolledDeviceUID)
            assertNull(controller.profileForDevice("bt:2:"))

            // 1-click Reset wipes persisted voiceprint completely.
            controller.reset()
            assertNull(controller.profile.value)
            assertFalse(profileFile.exists())

            // Reloading after reset finds nothing.
            assertNull(store.load())
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun aGhostTakeIsFilteredButTeachesVoiceLockNothing() {
        val tempDir = Files.createTempDirectory("voicelock-ghost-android").toFile()
        try {
            val profileFile = File(tempDir, "voice-lock-profile.json")
            val controller = VoiceLockController(VoiceLockProfileStore(profileFile), PitchEmbedder())
            val owner = voicedSpeechSignal(4.2, fundamentalHz = 150.0)
            val stranger = voicedSpeechSignal(4.2, fundamentalHz = 290.0)
            val words = listOf(VoiceLockTimedWord(0.2, 1.0), VoiceLockTimedWord(1.2, 2.0))

            repeat(4) { controller.filterWordsAndMaybeEnroll(true, owner, words, "builtin:1:", learn = false) }
            assertNull(controller.profile.value)
            assertFalse(profileFile.exists())

            repeat(3) { controller.filterWordsAndMaybeEnroll(true, owner, words, "builtin:1:") }
            assertTrue(controller.hasEnrolledVoice)
            val left = controller.filterWordsAndMaybeEnroll(true, stranger, words, "builtin:1:", learn = false)
            assertTrue(left is VoiceLockWordFilterResult.SuppressAll || left == VoiceLockWordFilterResult.KeepSubset(emptyList()))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun controllerFilterWordsKeepsOwnerAndDropsBystanderInterruption() {
        val tempDir = Files.createTempDirectory("voicelock-viterbi-android").toFile()
        try {
            val store = VoiceLockProfileStore(File(tempDir, "voice-lock-profile.json"))
            val controller = VoiceLockController(store = store, embedder = PitchEmbedder())
            val userClip = voicedSpeechSignal(4.2, amplitude = 0.20f, fundamentalHz = 150.0)
            val words = listOf(
                VoiceLockTimedWord(0.16, 0.72),
                VoiceLockTimedWord(0.72, 1.28),
                VoiceLockTimedWord(1.76, 2.32),
                VoiceLockTimedWord(2.32, 2.88),
                VoiceLockTimedWord(3.36, 3.92),
                VoiceLockTimedWord(3.92, 4.48),
            )
            val mixed = voicedSpeechSignal(1.5, amplitude = 0.20f, fundamentalHz = 150.0) +
                voicedSpeechSignal(1.5, amplitude = 0.20f, fundamentalHz = 290.0) +
                voicedSpeechSignal(1.6, amplitude = 0.20f, fundamentalHz = 150.0)

            // Disabled -> byte-identical pass-through.
            assertEquals(
                VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.PROFILE_NOT_READY),
                controller.filterWordsAndMaybeEnroll(false, mixed, words, "builtin:1:"),
            )

            // Enroll over first 12 s.
            repeat(3) {
                assertEquals(
                    VoiceLockWordFilterResult.PassThrough(VoiceLockKeepReason.PROFILE_NOT_READY),
                    controller.filterWordsAndMaybeEnroll(true, userClip, words.take(2), "builtin:1:"),
                )
            }
            assertTrue(controller.profile.value?.isReady == true)

            // Mixed clip keeps owner words [0, 1, 4, 5] and strips stranger [2, 3].
            assertEquals(
                VoiceLockWordFilterResult.KeepSubset(listOf(0, 1, 4, 5)),
                controller.filterWordsAndMaybeEnroll(true, mixed, words, "builtin:1:"),
            )
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun nativeSpeakerEmbedderDiscoversWeightBinAndFailsOpenWhenMissingOrWrongSize() {
        val tempDir = Files.createTempDirectory("voicelock-weight-test").toFile()
        try {
            val embedder = NativeSpeakerEmbedder(tempDir)
            assertFalse(embedder.isAvailable)
            assertNull(embedder.modelFile())
            assertNull(embedder.embed(voicedSpeechSignal(2.0)))

            val speakerDir = File(tempDir, "speaker").apply { mkdirs() }
            val weightFile = File(speakerDir, "weight.bin")
            weightFile.writeBytes(byteArrayOf(1, 2, 3, 4))
            assertFalse(embedder.isAvailable)
            assertNull(embedder.modelFile())
            assertNull(embedder.embed(voicedSpeechSignal(2.0)))

            RandomAccessFile(weightFile, "rw").use { it.setLength(NativeSpeakerEmbedder.SPEAKER_WEIGHT_BYTES) }
            assertEquals(weightFile.absolutePath, embedder.modelFile()?.absolutePath)
            assertTrue(embedder.isAvailable)
            embedder.close()
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Serializable
    private data class ConformanceStats(
        val rmsDBFS: Double,
        val voicingRatio: Double,
        val spectralFlatness: Double,
        val voicedSeconds: Double,
    )

    @Serializable
    private data class ConformanceCase(
        val name: String,
        val enabled: Boolean,
        val profileReady: Boolean,
        val enrolledSeconds: Double,
        val enrolledDeviceUID: String? = null,
        val activeDeviceUID: String? = null,
        val stats: ConformanceStats,
        val words: List<List<Double>>,
        val wholeSimilarity: Float? = null,
        val stepSimilarities: List<Float>? = null,
        val expectedKind: String,
        val expectedReason: String? = null,
        val expectedKept: List<Int>? = null,
    )

    private fun keepReasonFromCamel(name: String): VoiceLockKeepReason = when (name) {
        "profileNotReady" -> VoiceLockKeepReason.PROFILE_NOT_READY
        "microphoneChanged" -> VoiceLockKeepReason.MICROPHONE_CHANGED
        "tooShort" -> VoiceLockKeepReason.TOO_SHORT
        "tooQuiet" -> VoiceLockKeepReason.TOO_QUIET
        "whisperProfile" -> VoiceLockKeepReason.WHISPER_PROFILE
        "similarityUnavailable" -> VoiceLockKeepReason.SIMILARITY_UNAVAILABLE
        "speakerMatched" -> VoiceLockKeepReason.SPEAKER_MATCHED
        else -> error("Unknown keep reason: $name")
    }

    @Test
    fun viterbiWordFilterMatchesSharedConformanceFixtures() {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        var fixtureFile: File? = null
        while (dir != null) {
            val candidate = File(dir, "core/conformance/fixtures/voice-lock.jsonl")
            if (candidate.isFile) {
                fixtureFile = candidate
                break
            }
            dir = dir.parentFile
        }
        assertNotNull("voice-lock.jsonl fixture must be reachable from test cwd", fixtureFile)

        val json = Json { ignoreUnknownKeys = true }
        val lines = fixtureFile!!.readLines().filter { it.isNotBlank() }
        assertTrue(lines.size >= 19)

        val gate = VoiceLockGate()
        val config = VoiceLockWordFilterConfig()

        for (line in lines) {
            val tc = json.decodeFromString<ConformanceCase>(line)
            val stats = VoiceLockAudioStats(
                rmsDBFS = tc.stats.rmsDBFS,
                voicingRatio = tc.stats.voicingRatio,
                spectralFlatness = tc.stats.spectralFlatness,
                voicedSeconds = tc.stats.voicedSeconds,
            )
            val profile = if (tc.profileReady) {
                VoiceLockProfile(
                    embedding = unitVector(0).toList(),
                    enrolledSeconds = tc.enrolledSeconds,
                    sampleCount = 3,
                    enrolledDeviceUID = tc.enrolledDeviceUID,
                    updatedAt = "2026-12-15T00:00:00Z",
                )
            } else {
                null
            }
            val words = tc.words.map { VoiceLockTimedWord(it[0], it[1]) }
            val got = gate.viterbiFilterWords(
                enabled = tc.enabled,
                stats = stats,
                activeDeviceUID = tc.activeDeviceUID,
                profile = profile,
                words = words,
                wholeSimilarity = tc.wholeSimilarity,
                stepSimilarities = tc.stepSimilarities?.toFloatArray(),
                config = config,
            )
            when (tc.expectedKind) {
                "passThrough" -> {
                    val want = keepReasonFromCamel(tc.expectedReason!!)
                    assertEquals("case ${tc.name} failed", VoiceLockWordFilterResult.PassThrough(want), got)
                }
                "suppressAll" -> {
                    assertTrue("case ${tc.name} expected SuppressAll, got $got", got is VoiceLockWordFilterResult.SuppressAll)
                }
                "keepSubset" -> {
                    assertEquals("case ${tc.name} failed", VoiceLockWordFilterResult.KeepSubset(tc.expectedKept!!), got)
                }
                else -> error("Unknown expectedKind ${tc.expectedKind} in ${tc.name}")
            }
        }
    }

    @Test
    fun prepareSpeakerConditioningRequiresEnabledReadyProfileAndMatchingMic() {
        val tempDir = Files.createTempDirectory("vl-ts-cond").toFile()
        try {
            val embedder = object : VoiceEmbedder {
                override val isAvailable: Boolean = true
                override fun embed(samples: FloatArray): FloatArray = unitVector(0)
                override fun buildFddt(samples: FloatArray, voiceprint: FloatArray): FloatArray {
                    val steps = (samples.size / 1280).coerceAtLeast(1)
                    return FloatArray(steps * 4) { i -> if (i % 4 == 3) 1f else 0.75f }
                }
            }
            val controller = VoiceLockController(
                store = VoiceLockProfileStore(File(tempDir, "voice-lock-profile.json")),
                embedder = embedder,
            )
            val clip = voicedSpeechSignal(durationSeconds = 4.2, amplitude = 0.20f, fundamentalHz = 160.0)

            assertNull(controller.prepareSpeakerConditioning(enabled = false, samples16k = clip, activeDeviceUID = "mic-A"))
            assertNull(controller.prepareSpeakerConditioning(enabled = true, samples16k = clip, activeDeviceUID = "mic-A"))

            repeat(3) {
                controller.evaluateAndMaybeEnroll(enabled = true, samples16k = clip, activeDeviceUID = "mic-A")
            }
            assertTrue(controller.isProfileReady)

            val prepared = controller.prepareSpeakerConditioning(
                enabled = true,
                samples16k = clip,
                activeDeviceUID = "mic-A",
            )
            assertNotNull(prepared)
            assertEquals(VoiceLockGate.EMBEDDING_DIMENSION, prepared!!.first.size)
            assertTrue(prepared.second.isNotEmpty() && prepared.second.size % 4 == 0)

            assertNull(controller.prepareSpeakerConditioning(enabled = true, samples16k = clip, activeDeviceUID = "mic-B"))
            assertNull(controller.prepareSpeakerConditioning(enabled = false, samples16k = clip, activeDeviceUID = "mic-A"))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun switchingMicrophonePreservesPreviousMicrophoneProfile() {
        val tempDir = kotlin.io.path.createTempDirectory("voicelock-per-mic").toFile()
        try {
            val storeFile = File(tempDir, "voice-lock-profile.json")
            val embedder = PitchEmbedder()
            val controller = VoiceLockController(
                store = VoiceLockProfileStore(storeFile),
                embedder = embedder,
            )
            val ownerClip = voicedSpeechSignal(durationSeconds = 4.2, amplitude = 0.20f, fundamentalHz = 160.0)
            val strangerClip = voicedSpeechSignal(durationSeconds = 4.2, amplitude = 0.20f, fundamentalHz = 280.0)

            repeat(3) {
                controller.evaluateAndMaybeEnroll(enabled = true, samples16k = ownerClip, activeDeviceUID = "mic-A")
            }
            assertTrue(controller.isProfileReady("mic-A"))
            assertFalse(controller.isProfileReady("mic-B"))

            // Switching to mic-B fails open and must not teach a stranger.
            val onNewMic = controller.evaluateAndMaybeEnroll(enabled = true, samples16k = ownerClip, activeDeviceUID = "mic-B")
            assertEquals(VoiceLockDecision.Keep(VoiceLockKeepReason.MICROPHONE_CHANGED), onNewMic)
            assertTrue(controller.isProfileReady("mic-A"))

            // Switching back to mic-A immediately filters strangers again.
            val backOnMicA = controller.evaluateAndMaybeEnroll(enabled = true, samples16k = strangerClip, activeDeviceUID = "mic-A")
            assertTrue(backOnMicA is VoiceLockDecision.SuppressStranger)

            // Reloading from disk preserves only the taught profile.
            val reloaded = VoiceLockController(
                store = VoiceLockProfileStore(storeFile),
                embedder = embedder,
            )
            assertTrue(reloaded.isProfileReady("mic-A"))
            assertNull(reloaded.profileForDevice("mic-B"))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun incomingIntentPolicyPreventsReplayOnRecreationAndClearsActionableIntents() {
        assertTrue(com.waiwai.openramble.IncomingIntentPolicy.shouldHandleOnCreate(savedInstanceStatePresent = false))
        assertFalse(com.waiwai.openramble.IncomingIntentPolicy.shouldHandleOnCreate(savedInstanceStatePresent = true))
        assertTrue(com.waiwai.openramble.IncomingIntentPolicy.shouldConsumeAndClear(android.content.Intent.ACTION_VIEW))
        assertTrue(com.waiwai.openramble.IncomingIntentPolicy.shouldConsumeAndClear(android.content.Intent.ACTION_SEND))
        assertFalse(com.waiwai.openramble.IncomingIntentPolicy.shouldConsumeAndClear(android.content.Intent.ACTION_MAIN))
    }

    @Test
    fun activeTeachingDiagnosesRejectionsAndEnrollsTwelveSeconds() {
        val tempDir = Files.createTempDirectory("voicelock-teach-test").toFile()
        try {
            val embedder = PitchEmbedder()
            val controller = VoiceLockController(
                store = VoiceLockProfileStore(File(tempDir, "voice-lock-profile.json")),
                embedder = embedder,
            )
            val quiet = voicedSpeechSignal(durationSeconds = 3.0, amplitude = 0.0005f, fundamentalHz = 150.0)
            val noisy = whisperLikeNoiseSignal(durationSeconds = 3.0, amplitude = 0.08f)
            val owner = voicedSpeechSignal(durationSeconds = 4.2, amplitude = 0.20f, fundamentalHz = 150.0)
            val stranger = voicedSpeechSignal(durationSeconds = 4.2, amplitude = 0.20f, fundamentalHz = 290.0)

            assertEquals(
                VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_QUIET),
                controller.enrollTeachingChunk(quiet, "mic-A"),
            )
            assertEquals(
                VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.TOO_NOISY),
                controller.enrollTeachingChunk(noisy, "mic-A"),
            )

            val first = controller.enrollTeachingChunk(owner, "mic-A")
            assertTrue(first is VoiceLockEnrollResult.Accepted)
            assertFalse((first as VoiceLockEnrollResult.Accepted).profile.isReady)

            assertEquals(
                VoiceLockEnrollResult.Rejected(VoiceLockEnrollmentRejection.ANOTHER_VOICE),
                controller.enrollTeachingChunk(stranger, "mic-A"),
            )

            controller.enrollTeachingChunk(owner, "mic-A")
            val third = controller.enrollTeachingChunk(owner, "mic-A")
            assertTrue(third is VoiceLockEnrollResult.Accepted && third.profile.isReady)
            assertTrue(controller.isProfileReady("mic-A"))
            assertFalse(controller.isProfileReady("mic-B"))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Serializable
    private data class PolicyConformanceCase(
        val name: String,
        val hasSpeakerCond: Boolean,
        val voiceLockEnabled: Boolean,
        val useNativeCond: Boolean,
        val usePostFilter: Boolean,
    )

    @Test
    fun voiceLockPolicyMatchesSharedConformanceFixtures() {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        var fixtureFile: File? = null
        while (dir != null) {
            val candidate = File(dir, "core/conformance/fixtures/voice-lock-policy.jsonl")
            if (candidate.isFile) {
                fixtureFile = candidate
                break
            }
            dir = dir.parentFile
        }
        assertNotNull("voice-lock-policy.jsonl fixture must be reachable from test cwd", fixtureFile)

        val json = Json { ignoreUnknownKeys = true }
        val lines = fixtureFile!!.readLines().filter { it.isNotBlank() }
        assertEquals(4, lines.size)

        for (line in lines) {
            val tc = json.decodeFromString<PolicyConformanceCase>(line)
            val got = VoiceLockFilterMode.resolve(tc.hasSpeakerCond, tc.voiceLockEnabled)
            assertEquals("policy case ${tc.name} native", tc.useNativeCond, got.useNativeConditioning)
            assertEquals("policy case ${tc.name} post", tc.usePostFilter, got.usePostFilter)
        }
    }
}
