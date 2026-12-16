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
        assertEquals("openramble-voice-v4-gguf", manifest.modelID)
        assertEquals("OpenRamble Voice v4", manifest.displayName)
        assertEquals(486280128L, manifest.totalBytes)

        val urls = manifest.urlsFor(manifest.primaryFile)
        assertEquals(2, urls.size)
        assertTrue(urls[0].startsWith("https://huggingface.co/mikwiseman/openramble-voice-v4-gguf/resolve/"))
        assertTrue(urls[1].startsWith("https://github.com/mikwiseman/openramble/releases/download/models-3240900a/"))
    }

    @Test
    fun rejectsUnsafePaths() {
        assertFalse(ModelManifest.isSafeRelativePath("../secret.gguf"))
        assertFalse(ModelManifest.isSafeRelativePath("/etc/passwd"))
        assertFalse(ModelManifest.isSafeRelativePath("a\\b.gguf"))
        assertTrue(ModelManifest.isSafeRelativePath("openramble-voice-v4-Q4_K_M.gguf"))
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
        val broken = shippingJson.replace("openramble-voice-v4-Q4_K_M.gguf", "../../evil.gguf")
        ModelManifest.parse(broken)
    }
}
