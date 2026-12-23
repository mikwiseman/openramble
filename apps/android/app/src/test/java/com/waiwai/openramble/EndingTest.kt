package com.waiwai.openramble

import android.content.Intent
import com.waiwai.openramble.engine.EngineWork
import com.waiwai.openramble.engine.RunningWork
import com.waiwai.openramble.model.TakeFailure
import com.waiwai.openramble.system.AudioImportException
import com.waiwai.openramble.system.ServiceState
import com.waiwai.openramble.system.WavFile
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException
import kotlin.random.Random

/** What ends early ends only itself. */
class EndingTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @Test
    fun onlyTheOwnRecognitionIsCutShort() {
        val work = RunningWork()
        val preview = Any()
        val calls = mutableListOf<String>()
        work.begin(null) { calls += "earlier dictation" }
        work.abort(preview) { calls += "aborted" }
        work.end()
        work.begin(preview) { calls += "preview" }
        work.abort(preview) { calls += "aborted" }
        work.end()
        work.abort(preview) { calls += "aborted" }
        assertEquals(listOf("earlier dictation", "preview", "aborted"), calls)
    }

    @Test
    fun whatIsCalledOffWhileItWaitsDoesNotBegin() {
        val work = RunningWork()
        val early = EngineWork()
        assertTrue(work.begin(null) {})
        early.isOver = true
        work.abort(early) { error("another dictation runs") }
        work.end()
        assertFalse(work.begin(early) { error("it is over") })
        assertTrue("the next one is not", work.begin(EngineWork()) {})
    }

    @Test
    fun aServiceStoppedBeforeItsNotificationStopsItselfAfterIt() {
        val quick = ServiceState()
        val only = quick.start()
        assertFalse("Android would end the app", quick.stop())
        assertTrue(quick.begun(only))

        val usual = ServiceState()
        assertFalse(usual.begun(usual.start()))
        assertTrue(usual.stop())

        // Paused, continued and paused again before Android has started the second one.
        val second = usual.start()
        assertFalse(usual.stop())
        assertTrue(usual.begun(second))
    }

    @Test
    fun aServiceWhoseNotificationIsRefusedIsNotStoppedInPlaceOfTheNext() {
        val state = ServiceState()
        assertTrue(state.begun(state.start(), isShown = false))
        val next = state.start()
        assertFalse("it has shown nothing yet", state.stop())
        assertTrue(state.begun(next))
    }

    /** Android's side of the service, as far as it matters here. It hands over each start later. */
    private class Android {
        private class Service(var isAwaited: Boolean = true, var isShown: Boolean = false)

        private val state = ServiceState()
        private val waiting = ArrayDeque<() -> Unit>()
        private var service: Service? = null
        val isShown get() = service?.isShown == true

        fun start() {
            val number = state.start()
            val its = service ?: Service().also { service = it }
            its.isAwaited = !its.isShown
            waiting += {
                // A service that is gone is still handed what was waiting for it, and shows nothing.
                if (service === its) its.apply { isAwaited = false; isShown = true }
                if (state.begun(number) && service === its) end()
            }
        }

        fun stop() {
            if (state.stop()) end()
        }

        private fun end() {
            check(service?.isAwaited != true) { "Android ends the app" }
            service = null
        }

        fun handOver(count: Int = waiting.size) = repeat(minOf(count, waiting.size)) { waiting.removeFirst()() }
    }

    @Test
    fun aServiceThatIsGoneSaysNothingAboutTheNextOne() = Android().run {
        start()
        handOver()
        // Paused and continued faster than Android hands over the starts.
        stop(); start()
        stop(); start()
        handOver(1)
        stop(); start()
        handOver(1)
        stop(); start()
        handOver()
        assertTrue("it records and says so", isShown)
    }

    @Test
    fun theNotificationIsThereWhileItRecordsAndNeverEndsTheApp() {
        val chance = Random(20261223)
        repeat(2_000) {
            val android = Android()
            var records = false
            repeat(30) {
                when (chance.nextInt(4)) {
                    0 -> { android.start(); records = true }
                    1 -> { android.stop(); records = false }
                    2 -> { android.stop(); android.start(); records = true }
                    else -> android.handOver(chance.nextInt(3))
                }
            }
            android.handOver()
            assertEquals(records, android.isShown)
        }
    }

    @Test
    fun anOldIntentIsNotAnsweredAgainFromTheRecentApps() {
        val recent = Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY
        assertFalse(IncomingIntentPolicy.shouldHandleOnCreate(savedInstanceStatePresent = false, flags = recent))
        assertTrue(IncomingIntentPolicy.shouldHandleOnCreate(false, Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    @Test
    fun aFullPhoneIsNotAnUnreadableFile() {
        val full = IOException("write failed", IOException("write failed: ENOSPC (No space left on device)"))
        assertEquals(TakeFailure.NO_SPACE, AudioImportException.failureOf(full))
        assertEquals(TakeFailure.FILE_UNREADABLE, AudioImportException.failureOf(IOException("broken")))
    }

    @Test
    fun aFileDecodedPieceByPieceSoundsAsBefore() {
        for (rate in listOf(8_000, 16_000, 22_050, 44_100, 48_000)) {
            val heard = FloatArray(rate / 3 + 7) { kotlin.math.sin(it * 0.05).toFloat() * 0.8f }
            val file = tmp.newFile("$rate.wav")
            val seconds = WavFile.Writer(file, rate).use { out ->
                heard.forEach(out::add)
                out.finish(file)
            }
            val expected = WavFile.resampleLinear(heard, rate, WavFile.SAMPLE_RATE)
            assertEquals("$rate", expected.size / 16_000.0, seconds, 2.0 / 16_000)
            assertArrayEquals("$rate", expected, WavFile.readAsFloats(file).copyOf(expected.size), 2f / 32768f)
        }
        val nothing = tmp.newFile("nothing.wav")
        assertEquals(0.0, WavFile.Writer(nothing, 48_000).use { it.finish(nothing) }, 0.0)
    }
}
