package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeSpeakerEmbedder
import com.waiwai.openramble.model.ModelFailure
import com.waiwai.openramble.model.ModelFileSpec
import com.waiwai.openramble.model.ModelManifest
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.model.VoiceEmbedder
import com.waiwai.openramble.model.VoiceLockController
import com.waiwai.openramble.model.VoiceLockGate
import com.waiwai.openramble.model.VoiceLockMath
import com.waiwai.openramble.model.VoiceLockProfileStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.security.MessageDigest
import kotlin.math.PI
import kotlin.math.sin

@OptIn(ExperimentalCoroutinesApi::class)
class ModelUpgradeFallbackTest {
    @get:Rule val folder = TemporaryFolder()

    private val v51Manifest = ModelManifest.parse(
        File("src/main/assets/model-manifest.json").readText(),
    )

    private val bundledFallbacks = ModelManifest.parseList(
        File("src/main/assets/previous-model-manifest.json").readText(),
    )

    private val shippingSpeaker = ModelManifest.parse(
        File("src/main/assets/speaker-model-manifest.json").readText(),
    )

    // Exercise the forward upgrade independently of which model is the default.
    private val candidateV52 = bundledFallbacks.single { it.modelID == "openramble-voice-v5-2-gguf" }
    private val candidateFallbacks = listOf(v51Manifest) + (bundledFallbacks - candidateV52)

    /** What every phone holds before this update. */
    private val v5Manifest = bundledFallbacks.first()

    private val v4Manifest: ModelManifest
        get() = candidateFallbacks.first {
            it.modelID == "openramble-voice-v4-gguf" &&
                it.primaryFile.sha256 == "3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d"
        }

    private fun installSparseModel(
        root: File,
        manifest: ModelManifest,
        writeMagic: Boolean = true,
        byteCountOverride: Long? = null,
        markerJson: String? = """{"modelID":"${manifest.modelID}","revision":"${manifest.revision}","verifiedAtMs":1700000000000}""",
    ): File {
        val file = manifest.modelFile(root)
        file.parentFile!!.mkdirs()
        val length = byteCountOverride ?: manifest.primaryFile.byteCount
        RandomAccessFile(file, "rw").use { raf ->
            if (writeMagic && manifest.primaryFile.path.endsWith(".gguf", ignoreCase = true) && length >= 4L) {
                raf.write("GGUF".toByteArray(Charsets.US_ASCII))
            }
            raf.setLength(length)
        }
        if (markerJson != null) {
            val marker = manifest.readyMarker(root)
            marker.parentFile!!.mkdirs()
            marker.writeText(markerJson)
        }
        return file
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun voicedSpeechSignal(durationSeconds: Double): FloatArray {
        val count = (durationSeconds * VoiceLockGate.SAMPLE_RATE).toInt()
        val twoPi = 2.0 * PI
        return FloatArray(count) { i ->
            val t = i.toDouble() / VoiceLockGate.SAMPLE_RATE.toDouble()
            val s = 0.75 * sin(twoPi * 160.0 * t) + 0.25 * sin(twoPi * 320.0 * t)
            0.20f * s.toFloat()
        }
    }

    @Test
    fun shippingAssetsBundlePreviousMobileManifestsForOfflineUpgrade() {
        val rawArray = File("src/main/assets/previous-model-manifest.json").readText()
        val parsed = ModelManifest.parseList(rawArray)
        assertTrue("Expected v5, v5.2, v4, and v3 fallback manifests", parsed.size >= 4)

        assertFalse(parsed.any { it.modelID == v51Manifest.modelID })
        assertEquals(735_786_948L, candidateV52.primaryFile.byteCount)
        val v51 = v51Manifest
        assertEquals("openramble-voice-v5-1-gguf", v51.modelID)
        assertEquals("openramble-voice-v5-Q4_careful.gguf", v51.primaryFile.path)
        assertEquals(489_487_844L, v51.primaryFile.byteCount)
        assertEquals(
            "39a5c29e02fa8f1a49162e4a3d97485912e93b0aeaeeb7e7c5c1420069573fe2",
            v51.primaryFile.sha256,
        )

        assertEquals("openramble-voice-v5-gguf", v5Manifest.modelID)
        assertEquals("v5", v5Manifest.version)
        assertEquals("openramble-voice-v5-Q4_plus_heads.gguf", v5Manifest.primaryFile.path)
        assertEquals(489_487_844L, v5Manifest.primaryFile.byteCount)
        assertEquals(
            "c1e8dc0924f70dc02f5415dea425768e016f6bb84c35df73585b6d7382cba0c4",
            v5Manifest.primaryFile.sha256,
        )

        val v4 = parsed.first { it.modelID == "openramble-voice-v4-gguf" }
        assertEquals("openramble-voice-v4-Q4_K_M.gguf", v4.primaryFile.path)
        assertEquals(486_280_128L, v4.primaryFile.byteCount)
        assertEquals(
            "3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d",
            v4.primaryFile.sha256,
        )

        // parseList also accepts a single manifest object cleanly.
        val single = ModelManifest.parseList(File("src/main/assets/model-manifest.json").readText())
        assertEquals(listOf(v51Manifest), single)
    }

    @Test
    fun aPhoneWithTheFileOfTheVersionBeforeGoesOnWritingOffline() = runTest {
        val before = installSparseModel(folder.root, v5Manifest)
        val opened = mutableListOf<File?>()
        val setup = ModelSetup(
            manifest = v51Manifest, modelsRoot = folder.root, scope = this,
            onReadyChanged = { opened += it }, speakerManifest = shippingSpeaker,
            previousManifests = bundledFallbacks,
            downloader = { _, _, _, _ -> error("nothing is downloaded before the person asks") },
        )
        setup.refresh()

        assertEquals(listOf<File?>(before), opened)
        assertEquals(ModelPhase.Ready(before), setup.phase.value)
        assertTrue("Settings offers the new file", setup.upgradeAvailable.value)
        assertTrue(before.isFile)
    }

    @Test
    fun stableBuildCanUseAnOfflineCandidateUntilTheDefaultOpens() = runTest {
        val previous = installSparseModel(folder.root, candidateV52)
        val opened = mutableListOf<File?>()
        val setup = ModelSetup(
            manifest = v51Manifest, modelsRoot = folder.root, scope = this,
            onReadyChanged = { opened += it },
            previousManifests = bundledFallbacks,
            downloader = { _, _, _, _ -> error("Offline startup must not download anything") },
        )
        setup.refresh()
        assertEquals(listOf<File?>(previous), opened)
        assertTrue(previous.exists())
        assertTrue(setup.upgradeAvailable.value)

        val stable = installSparseModel(folder.root, v51Manifest)
        setup.refresh()
        assertEquals(listOf<File?>(previous, stable), opened)
        assertEquals(v51Manifest, setup.activeManifest.value)
        assertFalse(setup.upgradeAvailable.value)
    }

    @Test
    fun offlineUpgradeFromV51KeepsExistingModelReadyWithoutRedownload() = runTest {
        val v51File = installSparseModel(folder.root, v51Manifest)

        val opened = mutableListOf<File?>()
        val setup = ModelSetup(
            manifest = candidateV52,
            modelsRoot = folder.root,
            scope = this,
            onReadyChanged = { opened += it },
            previousManifests = candidateFallbacks,
            downloader = { _, _, _, _ -> error("Offline startup must not download anything") },
        )

        assertTrue("v5.1 already on disk must be ready at cold start", setup.isReady)
        assertEquals(ModelPhase.Ready(v51File), setup.phase.value)
        assertEquals(v51Manifest, setup.activeManifest.value)
        assertTrue(setup.upgradeAvailable.value)
        assertEquals("v5.1", setup.activeManifest.value.version)

        setup.refresh()

        assertEquals(ModelPhase.Ready(v51File), setup.phase.value)
        assertEquals(listOf<File?>(v51File), opened)
        assertTrue(setup.upgradeAvailable.value)
        assertTrue("v5.1 weights must stay on disk while active", v51File.exists())
    }

    @Test
    fun offlineUpgradeFromV4KeepsExistingModelReadyWithoutRedownload() = runTest {
        val v4File = installSparseModel(folder.root, v4Manifest)

        val opened = mutableListOf<File?>()
        val setup = ModelSetup(
            manifest = candidateV52,
            modelsRoot = folder.root,
            scope = this,
            onReadyChanged = { opened += it },
            previousManifests = candidateFallbacks,
            downloader = { _, _, _, _ -> error("Offline startup must not download anything") },
        )

        assertTrue("v4 already on disk must be ready at cold start", setup.isReady)
        assertEquals(v4Manifest, setup.activeManifest.value)
        assertEquals("v4", setup.activeManifest.value.version)

        setup.refresh()

        assertEquals(ModelPhase.Ready(v4File), setup.phase.value)
        assertEquals(listOf<File?>(v4File), opened)
        assertTrue(setup.upgradeAvailable.value)
    }

    @Test
    fun prefersV52WhenBothV51AndV52AreInstalledAndRetiresV51AfterEngineOpens() = runTest {
        val v51File = installSparseModel(folder.root, v51Manifest)
        val v52File = installSparseModel(folder.root, candidateV52)

        var v51ExistedWhenV52Opened = false
        val opened = mutableListOf<File?>()
        val setup = ModelSetup(
            manifest = candidateV52,
            modelsRoot = folder.root,
            scope = this,
            onReadyChanged = { file ->
                opened += file
                if (file == v52File) {
                    v51ExistedWhenV52Opened = v51File.exists()
                }
            },
            previousManifests = candidateFallbacks,
        )

        assertEquals(ModelPhase.Ready(v52File), setup.phase.value)
        assertEquals(candidateV52, setup.activeManifest.value)
        assertFalse(setup.upgradeAvailable.value)

        setup.refresh()

        assertEquals(ModelPhase.Ready(v52File), setup.phase.value)
        assertEquals(listOf<File?>(v52File), opened)
        assertTrue("Previous model files must only be removed after engine switches", v51ExistedWhenV52Opened)
        assertFalse("Old v5.1 directory should be retired once v5.2 is open", File(folder.root, v51Manifest.modelID).exists())
        assertTrue("v5.2 weights must remain intact", v52File.exists())
    }

    @Test
    fun rejectsTruncatedAndCorruptedPreviousModels() = runTest {
        // 1. Truncated v5.1 file even with a valid ready marker.
        val truncatedRoot = folder.newFolder("truncated")
        installSparseModel(
            truncatedRoot,
            v51Manifest,
            byteCountOverride = v51Manifest.primaryFile.byteCount - 4096L,
        )
        val truncatedOpened = mutableListOf<File?>()
        val truncatedSetup = ModelSetup(
            manifest = candidateV52,
            modelsRoot = truncatedRoot,
            scope = this,
            onReadyChanged = { truncatedOpened += it },
            previousManifests = candidateFallbacks,
        )
        assertFalse(truncatedSetup.isReady)
        truncatedSetup.refresh()
        assertEquals(ModelPhase.Absent, truncatedSetup.phase.value)
        assertEquals(listOf<File?>(null), truncatedOpened)

        // 2. Right-sized .gguf filled with zero bytes (invalid GGUF header) even with a ready marker.
        val zeroedRoot = folder.newFolder("zeroed")
        installSparseModel(zeroedRoot, v51Manifest, writeMagic = false)
        val zeroedOpened = mutableListOf<File?>()
        val zeroedSetup = ModelSetup(
            manifest = candidateV52,
            modelsRoot = zeroedRoot,
            scope = this,
            onReadyChanged = { zeroedOpened += it },
            previousManifests = candidateFallbacks,
        )
        assertFalse(zeroedSetup.isReady)
        zeroedSetup.refresh()
        assertEquals(ModelPhase.Absent, zeroedSetup.phase.value)
        assertEquals(listOf<File?>(null), zeroedOpened)

        // 3. Corrupt content bytes with valid GGUF header and mismatched/missing marker fails SHA-256.
        val goodBytes = "GGUFvalid-model-weights-v51".toByteArray(Charsets.US_ASCII)
        val badBytes = "GGUFcorrupted-weights-v51!!".toByteArray(Charsets.US_ASCII)
        assertEquals(goodBytes.size, badBytes.size)
        val smallPrev = ModelManifest(
            modelID = "openramble-voice-v5-gguf",
            repository = "mikwiseman/openramble-voice-v5-gguf",
            revision = "prev-rev",
            files = listOf(ModelFileSpec("model.gguf", goodBytes.size.toLong(), sha256Hex(goodBytes))),
        )
        val smallNext = ModelManifest(
            modelID = "openramble-voice-v5-2-gguf",
            repository = "mikwiseman/openramble-voice-v5-gguf",
            revision = "next-rev",
            files = listOf(ModelFileSpec("model-next.gguf", goodBytes.size.toLong(), sha256Hex(goodBytes))),
        )

        val corruptRoot = folder.newFolder("corrupt-sha")
        val corruptFile = smallPrev.modelFile(corruptRoot)
        corruptFile.parentFile!!.mkdirs()
        corruptFile.writeBytes(badBytes)
        // Corrupt/mismatched marker must force SHA-256 verification and reject bad bytes.
        smallPrev.readyMarker(corruptRoot).writeText("""{"modelID":"wrong-id","revision":"prev-rev"}""")
        val corruptOpened = mutableListOf<File?>()
        val corruptSetup = ModelSetup(
            manifest = smallNext,
            modelsRoot = corruptRoot,
            scope = this,
            onReadyChanged = { corruptOpened += it },
            previousManifests = listOf(smallPrev),
        )
        assertFalse(corruptSetup.isReady)
        corruptSetup.refresh()
        assertEquals(ModelPhase.Absent, corruptSetup.phase.value)
        assertEquals(listOf<File?>(null), corruptOpened)

        // 4. Valid unmarked weights with matching SHA-256 heal the marker and stay usable offline.
        val unmarkedRoot = folder.newFolder("valid-unmarked")
        val unmarkedFile = smallPrev.modelFile(unmarkedRoot)
        unmarkedFile.parentFile!!.mkdirs()
        unmarkedFile.writeBytes(goodBytes)
        val unmarkedOpened = mutableListOf<File?>()
        val unmarkedSetup = ModelSetup(
            manifest = smallNext,
            modelsRoot = unmarkedRoot,
            scope = this,
            onReadyChanged = { unmarkedOpened += it },
            previousManifests = listOf(smallPrev),
        )
        unmarkedSetup.refresh()
        assertEquals(ModelPhase.Ready(unmarkedFile), unmarkedSetup.phase.value)
        assertEquals(listOf<File?>(unmarkedFile), unmarkedOpened)
        assertTrue(smallPrev.readyMarker(unmarkedRoot).exists())
    }

    @Test
    fun upgradeFailureAndCancellationPreserveActiveV51UntilV52Verifies() = runTest {
        val v51File = installSparseModel(folder.root, v51Manifest)
        val opened = mutableListOf<File?>()
        var mode = "fail"
        val gate = CompletableDeferred<Unit>()
        var v51PresentDuringV52Open = false

        val setup = ModelSetup(
            manifest = candidateV52,
            modelsRoot = folder.root,
            scope = this,
            onReadyChanged = { file ->
                opened += file
                if (file == candidateV52.modelFile(folder.root)) {
                    v51PresentDuringV52Open = v51File.exists()
                }
            },
            previousManifests = candidateFallbacks,
            ioDispatcher = StandardTestDispatcher(testScheduler),
            downloader = { target, root, onProgress, onVerifying ->
                when (mode) {
                    "fail" -> throw IOException("Device is offline")
                    "hang" -> {
                        onProgress(1024L, target.totalBytes)
                        gate.await()
                        error("should have been cancelled")
                    }
                    else -> {
                        onProgress(target.totalBytes / 2, target.totalBytes)
                        onVerifying()
                        installSparseModel(root, target)
                    }
                }
            },
        )

        setup.refresh()
        assertEquals(ModelPhase.Ready(v51File), setup.phase.value)

        // 1. Offline failure during optional upgrade keeps v5.1 ready and open.
        setup.download()
        advanceUntilIdle()
        assertEquals(ModelPhase.Ready(v51File), setup.phase.value)
        assertEquals(ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED), setup.upgradePhase.value)
        assertEquals(listOf<File?>(v51File), opened)
        assertTrue(v51File.exists())

        // 2. Cancelling an in-flight upgrade keeps v5.1 ready and open.
        mode = "hang"
        setup.downloadUpgrade()
        advanceUntilIdle()
        assertTrue(setup.upgradePhase.value is ModelPhase.Downloading)
        setup.cancelUpgrade()
        advanceUntilIdle()
        assertEquals(ModelPhase.Ready(v51File), setup.phase.value)
        assertEquals(ModelPhase.Absent, setup.upgradePhase.value)
        assertEquals(listOf<File?>(v51File), opened)

        // 3. Successful upgrade switches to v5.2 and retires v5.1 only after opening v5.2.
        mode = "succeed"
        setup.downloadUpgrade()
        advanceUntilIdle()
        val v52File = candidateV52.modelFile(folder.root)
        assertEquals(ModelPhase.Ready(v52File), setup.phase.value)
        assertEquals(candidateV52, setup.activeManifest.value)
        assertFalse(setup.upgradeAvailable.value)
        assertEquals(listOf<File?>(v51File, v52File), opened)
        assertTrue("Old v5.1 must still exist until onReadyChanged closes its handle", v51PresentDuringV52Open)
        assertFalse("Old v5.1 directory must be retired after v5.2 opens", File(folder.root, v51Manifest.modelID).exists())
    }

    @Test
    fun preservesVoiceLockProfileAndSpeakerWeightsAcrossFallbackUpgradeAndRemove() = runTest {
        val modelsRoot = folder.newFolder("models")
        val profileFile = File(folder.root, "voice-lock-profile.json")

        val v51File = installSparseModel(modelsRoot, v51Manifest)
        val speakerFile = installSparseModel(modelsRoot, shippingSpeaker, writeMagic = false)

        val unitEmb = FloatArray(VoiceLockGate.EMBEDDING_DIMENSION).apply { this[0] = 1f }
        val normalized = VoiceLockMath.l2Normalize(unitEmb)!!
        val fixedEmbedder = object : VoiceEmbedder {
            override val isAvailable: Boolean = true
            override fun embed(samples: FloatArray): FloatArray = normalized
        }
        val voiceLock = VoiceLockController(
            store = VoiceLockProfileStore(profileFile),
            embedder = fixedEmbedder,
        )
        val clip = voicedSpeechSignal(4.2)
        repeat(3) {
            voiceLock.evaluateAndMaybeEnroll(true, clip, "builtin:1:")
        }
        assertTrue(voiceLock.knowsVoice)

        val setup = ModelSetup(
            manifest = candidateV52,
            modelsRoot = modelsRoot,
            scope = this,
            onReadyChanged = {},
            speakerManifest = shippingSpeaker,
            previousManifests = candidateFallbacks,
            ioDispatcher = StandardTestDispatcher(testScheduler),
            downloader = { target, root, _, _ -> installSparseModel(root, target) },
        )

        // Offline fallback preserves speaker readiness and Voice Lock profile.
        setup.refresh()
        assertEquals(ModelPhase.Ready(v51File), setup.phase.value)
        assertTrue(setup.isSpeakerReady)
        assertTrue(NativeSpeakerEmbedder(modelsRoot).isAvailable)
        assertTrue(VoiceLockController(VoiceLockProfileStore(profileFile), fixedEmbedder).knowsVoice)

        // Upgrading v5.1 -> v5.2 and retiring v5.1 preserves speaker weights & Voice Lock profile.
        setup.downloadUpgrade()
        advanceUntilIdle()
        assertEquals(ModelPhase.Ready(candidateV52.modelFile(modelsRoot)), setup.phase.value)
        assertTrue(speakerFile.exists())
        assertTrue(NativeSpeakerEmbedder(modelsRoot).isAvailable)
        assertTrue(VoiceLockController(VoiceLockProfileStore(profileFile), fixedEmbedder).knowsVoice)

        // Removing speech model removes speech weights while keeping Voice Lock profile and speaker weights intact.
        setup.removeModel()
        advanceUntilIdle()
        assertEquals(ModelPhase.Absent, setup.phase.value)
        assertFalse(File(modelsRoot, candidateV52.modelID).exists())
        assertFalse(File(modelsRoot, v51Manifest.modelID).exists())
        assertTrue(speakerFile.exists())
        assertTrue(profileFile.exists())
    }

    @Test
    fun retiringSameModelIdDifferentRevisionPreservesActiveRevision() = runTest {
        val oldRev = ModelManifest(
            modelID = "openramble-voice-shared-gguf",
            repository = "mikwiseman/openramble-voice-v5-gguf",
            revision = "rev-old",
            files = listOf(ModelFileSpec("voice.gguf", 16L, "a".repeat(64))),
        )
        val newRev = oldRev.copy(revision = "rev-new")
        val oldFile = installSparseModel(folder.root, oldRev)
        val newFile = installSparseModel(folder.root, newRev)

        val setup = ModelSetup(
            manifest = newRev,
            modelsRoot = folder.root,
            scope = this,
            onReadyChanged = {},
            previousManifests = listOf(oldRev),
        )
        setup.refresh()

        assertEquals(ModelPhase.Ready(newFile), setup.phase.value)
        assertFalse("Superseded revision should be retired", oldFile.parentFile!!.exists())
        assertTrue("Active revision must never be deleted", newFile.exists())
    }

    @Test
    fun engineFailureAtStartupReopensTheLastWorkingVoice() = runTest {
        val old = installSparseModel(folder.root, v51Manifest)
        val next = installSparseModel(folder.root, candidateV52)
        val opened = mutableListOf<File?>()
        val setup = ModelSetup(
            candidateV52, folder.root, this,
            onReadyChanged = { file ->
                opened += file
                if (file == next) error("Native engine rejected the new model")
            },
            previousManifests = candidateFallbacks,
        )

        setup.refresh()

        assertEquals(listOf<File?>(next, old), opened)
        assertTrue(old.exists())
        assertEquals(old, setup.readyFile)
        assertTrue(setup.upgradeAvailable.value)
        assertEquals(ModelPhase.Failed(ModelFailure.DAMAGED), setup.upgradePhase.value)
    }

    @Test
    fun rejectedUpgradeDoesNotClaimReadyAndReopensThePriorModel() = runTest {
        val old = installSparseModel(folder.root, v51Manifest)
        val opened = mutableListOf<File?>()
        val setup = ModelSetup(
            candidateV52, folder.root, this,
            onReadyChanged = { file ->
                opened += file
                if (file != old) error("Cannot open new GGUF")
            },
            previousManifests = candidateFallbacks,
            ioDispatcher = StandardTestDispatcher(testScheduler),
            downloader = { target, root, _, _ -> installSparseModel(root, target) },
        )
        setup.refresh()
        setup.downloadUpgrade()
        advanceUntilIdle()

        assertEquals(listOf<File?>(old, candidateV52.modelFile(folder.root), old), opened)
        assertTrue(old.exists())
        assertEquals(old, setup.readyFile)
        assertEquals(v51Manifest, setup.activeManifest.value)
        assertTrue(setup.upgradeAvailable.value)
        assertEquals(ModelPhase.Failed(ModelFailure.DAMAGED), setup.upgradePhase.value)
    }

    @Test
    fun malformedMarkerCannotCrashOfflineStartup() = runTest {
        val old = installSparseModel(folder.root, v51Manifest)
        installSparseModel(folder.root, candidateV52, markerJson = """{"revision":[]}""")
        val setup = ModelSetup(
            candidateV52, folder.root, this,
            onReadyChanged = {},
            previousManifests = candidateFallbacks,
        )
        assertEquals(old, setup.readyFile)
    }

    @Test
    fun noOpenableModelLeavesTheMicrophoneUnavailable() = runTest {
        installSparseModel(folder.root, candidateV52)
        val setup = ModelSetup(
            candidateV52, folder.root, this,
            onReadyChanged = { if (it != null) error("Cannot open model") },
        )
        setup.refresh()
        assertFalse(setup.isReady)
        assertEquals(ModelPhase.Failed(ModelFailure.DAMAGED), setup.phase.value)
    }

    @Test
    fun removalDuringAnEngineSwapCannotResurrectADeletedModel() = runTest {
        installSparseModel(folder.root, v51Manifest)
        val next = candidateV52.modelFile(folder.root)
        val release = CompletableDeferred<Unit>()
        val setup = ModelSetup(
            candidateV52, folder.root, this,
            onReadyChanged = { if (it == next) release.await() },
            previousManifests = candidateFallbacks,
            ioDispatcher = StandardTestDispatcher(testScheduler),
            downloader = { target, root, _, _ -> installSparseModel(root, target) },
        )
        setup.refresh()
        setup.downloadUpgrade()
        advanceUntilIdle()
        assertTrue(next.exists())
        setup.removeModel()
        advanceUntilIdle()
        release.complete(Unit)
        advanceUntilIdle()

        assertEquals(ModelPhase.Absent, setup.phase.value)
        assertFalse(next.exists())
        assertFalse(setup.upgradeAvailable.value)
    }
}
