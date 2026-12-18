package com.waiwai.openramble

import com.waiwai.openramble.model.ModelFileSpec
import com.waiwai.openramble.model.ModelManifest
import com.waiwai.openramble.model.ModelSetup
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ModelStartupTest {
    @get:Rule val folder = TemporaryFolder()

    @Test
    fun refreshWaitsForEngineEvenWhenTheModelIsAlreadyOnDisk() = runTest {
        val manifest = ModelManifest("test", "repo", "rev", files = listOf(ModelFileSpec("voice", 1, "")))
        val file = manifest.modelFile(folder.root)
        file.parentFile!!.mkdirs()
        file.writeBytes(byteArrayOf(1))
        manifest.readyMarker(folder.root).writeText("{}")

        var opened = false
        val setup = ModelSetup(manifest, folder.root, this, onReadyChanged = {
            delay(200)
            opened = it == file
        })
        assertTrue(setup.isReady)
        setup.refresh()
        assertTrue("A file shared at launch must wait for engine.open", opened)
    }
}
