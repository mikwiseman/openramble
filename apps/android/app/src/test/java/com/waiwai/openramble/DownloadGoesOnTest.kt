package com.waiwai.openramble

import com.waiwai.openramble.model.DownloadKeeper
import com.waiwai.openramble.model.ModelFailure
import com.waiwai.openramble.model.ModelFileSpec
import com.waiwai.openramble.model.ModelManifest
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.system.DownloadLine
import com.waiwai.openramble.system.ServerRefusedException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

/** The download of the speech model goes on without the person, and never says that it does when it does not. */
@OptIn(ExperimentalCoroutinesApi::class)
class DownloadGoesOnTest {
    @get:Rule val folder = TemporaryFolder()

    private val manifest = ModelManifest("test", "repo", "rev", files = listOf(ModelFileSpec("voice", 100, "")))

    private class Keeper(var accepts: Boolean = true) : DownloadKeeper {
        val calls = mutableListOf<String>()
        override fun begin(bytes: Long): Boolean = accepts.also { calls += "begin $bytes" }
        override fun end() { calls += "end" }
    }

    private val keeper = Keeper()
    private val arrived = ModelPhase.Ready(File(""))

    private fun TestScope.setup(download: suspend (onProgress: (Long) -> Unit) -> Unit) = ModelSetup(
        manifest, folder.root, this,
        onReadyChanged = {},
        ioDispatcher = StandardTestDispatcher(testScheduler),
        keeper = keeper,
        downloader = { target, root, onProgress, _ ->
            download { onProgress(it, target.totalBytes) }
            target.modelFile(root)
        },
    )

    private fun ModelSetup.shown(): ModelPhase = phase.value.let { if (it is ModelPhase.Ready) arrived else it }

    @Test
    fun aDownloadWaitsForTheNetworkAndGoesOnFromWhereItWas() = runTest {
        var online = false
        val setup = setup { progress ->
            progress(40)
            if (!online) throw IOException("the network is away")
        }
        setup.download()
        advanceUntilIdle()
        assertEquals(ModelPhase.Downloading(40, 100, waiting = true), setup.shown())
        assertEquals("the job is kept to start it again", listOf("begin 100"), keeper.calls)
        assertEquals(setup.phase.value, setup.underWay.first())

        online = true
        setup.resumeDownload()
        assertEquals("Android's job looks at once, and ends when it waits", ModelPhase.Downloading(40, 100), setup.shown())
        advanceUntilIdle()
        assertEquals(arrived, setup.shown())
        assertEquals(listOf("begin 100", "begin 100", "end"), keeper.calls)
        assertNull(setup.underWay.first())

        // The job can come once more after everything is there.
        setup.resumeDownload()
        advanceUntilIdle()
        assertEquals(3, keeper.calls.size)
    }

    @Test
    fun theJobThatStartsTheAppAgainFindsTheDownloadUnderWay() = runTest {
        val setup = setup { }
        assertNull(setup.underWay.first())
        setup.resumeDownload()
        assertEquals("before the job looks", ModelPhase.Downloading(0, 100), setup.shown())
        advanceUntilIdle()
        assertEquals(arrived, setup.shown())
    }

    @Test
    fun aPersonWhoComesBackDoesNotWaitForAndroid() = runTest {
        var tries = 0
        val setup = setup { progress ->
            progress(40)
            if (++tries == 1) throw IOException("the network is away")
        }
        setup.stopWaiting()
        advanceUntilIdle()
        assertEquals("nothing was asked for", 0, tries)
        setup.download()
        advanceUntilIdle()
        setup.stopWaiting()
        advanceUntilIdle()
        assertEquals(arrived, setup.shown())
    }

    @Test
    fun aServerThatRefusesIsNotTheNetwork() = runTest {
        val setup = setup { throw ServerRefusedException(404) }
        setup.download()
        advanceUntilIdle()
        assertEquals(ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED), setup.shown())
        assertEquals("end", keeper.calls.last())
    }

    @Test
    fun withoutTheJobNothingIsPromised() = runTest {
        keeper.accepts = false
        val setup = setup { throw IOException("the network is away") }
        setup.download()
        advanceUntilIdle()
        assertEquals(ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED), setup.shown())
    }

    @Test
    fun aDownloadThatNeverGetsAByteEnds() = runTest {
        var tries = 0
        val setup = setup { progress ->
            tries++
            progress(40)
            throw IOException("no way through")
        }
        setup.download()
        advanceUntilIdle()
        while (tries < 50 && setup.phase.value is ModelPhase.Downloading) {
            setup.resumeDownload()
            advanceUntilIdle()
        }
        assertEquals(5, tries)
        assertEquals(ModelPhase.Failed(ModelFailure.DOWNLOAD_STOPPED), setup.shown())
        assertEquals("end", keeper.calls.last())
    }

    @Test
    fun cancellingAndStartingAgainLeavesOneDownload() = runTest {
        val hang = CompletableDeferred<Unit>()
        var running = 0
        var most = 0
        var tries = 0
        val setup = setup { progress ->
            tries++
            most = maxOf(most, ++running)
            try {
                progress(40)
                if (tries == 1) hang.await()
            } finally {
                running--
            }
        }
        setup.download()
        advanceUntilIdle()
        setup.cancelDownload()
        assertEquals(ModelPhase.Absent, setup.shown())
        setup.download()
        advanceUntilIdle()
        assertEquals(arrived, setup.shown())
        assertEquals(1, most)
        assertEquals(2, tries)
    }

    @Test
    fun theNotificationSaysHowMuchIsThere() {
        assertEquals(DownloadLine(40), DownloadLine.of(ModelPhase.Downloading(40, 100)))
        assertEquals(DownloadLine(99), DownloadLine.of(ModelPhase.Downloading(999, 1000)))
        assertTrue(DownloadLine.of(ModelPhase.Verifying).percent == null)
    }
}
