package com.waiwai.openramble

import com.waiwai.openramble.model.ModelManifest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class ModelManifestTest {
    private val shippingJson = File("src/main/assets/model-manifest.json").readText()

    @Test
    fun parsesShippingManifestAndPrefersHuggingFace() {
        val manifest = ModelManifest.parse(shippingJson)
        assertEquals("openramble-voice-v5-2-gguf", manifest.modelID)
        assertEquals("Speech model v5.2", manifest.displayName)
        assertEquals(735786948L, manifest.totalBytes)

        val urls = manifest.urlsFor(manifest.primaryFile)
        assertEquals(2, urls.size)
        assertTrue(urls[0].startsWith("https://huggingface.co/mikwiseman/openramble-voice-v5-gguf/resolve/"))
        assertTrue(urls[1].startsWith("https://github.com/mikwiseman/openramble/releases/download/models-36073af6/"))
    }

    @Test
    fun rejectsUnsafePaths() {
        assertFalse(ModelManifest.isSafeRelativePath("../secret.gguf"))
        assertFalse(ModelManifest.isSafeRelativePath("/etc/passwd"))
        assertFalse(ModelManifest.isSafeRelativePath("a\\b.gguf"))
        assertTrue(ModelManifest.isSafeRelativePath("openramble-voice-v5.2-Q4_plus_top8.gguf"))
    }

    @Test(expected = IllegalArgumentException::class)
    fun refusesMalformedDigest() {
        val broken = shippingJson.replace(
            Regex("\"sha256\"\\s*:\\s*\"[^\"]+\""),
            "\"sha256\": \"not-a-valid-sha256\"",
        )
        ModelManifest.parse(broken)
    }

    @Test(expected = IllegalArgumentException::class)
    fun refusesEscapingPath() {
        val broken = shippingJson.replace("openramble-voice-v5.2-Q4_plus_top8.gguf", "../../evil.gguf")
        ModelManifest.parse(broken)
    }

    @Test
    fun parsesShippingSpeakerManifestAndResolvesWhereNativeEmbedderLooks() {
        val speakerJson = File("src/main/assets/speaker-model-manifest.json").readText()
        val speaker = ModelManifest.parse(speakerJson)
        assertEquals("speaker-diarization-coreml", speaker.modelID)
        assertEquals(7_243_904L, speaker.totalBytes)
        assertEquals("wespeaker_v2.mlmodelc/weights/weight.bin", speaker.primaryFile.path)
        assertEquals(
            "34004f6798d35cad7071e2fdc67e63faaa782f53697e1cb49bcb452cf81ae151",
            speaker.primaryFile.sha256,
        )

        val tempRoot = kotlin.io.path.createTempDirectory("openramble-speaker-test").toFile()
        try {
            val target = speaker.modelFile(tempRoot)
            target.parentFile?.mkdirs()
            target.writeBytes(ByteArray(7_243_904))
            val embedder = com.waiwai.openramble.engine.NativeSpeakerEmbedder(tempRoot)
            assertEquals(target.canonicalPath, embedder.modelFile()?.canonicalPath)
        } finally {
            tempRoot.deleteRecursively()
        }
    }
}
