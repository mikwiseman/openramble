package com.waiwai.openramble.system

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import java.io.File

/** What one recording has until its microphone was closed. Without a [file] the microphone never opened. */
internal class Heard(val file: File?, val seconds: Double, val deviceUid: String?)

/**
 * Opens and closes the microphone on [thread], because a phone takes up to a third of a second for it and nothing
 * can move on the screen meanwhile. [thread] does one thing after the other, in the order it was asked, so what was
 * asked last is how it ends. Every recording has an owner, and an owner whose recording is over changes nothing.
 * Without a [thread] all of it happens in place.
 */
internal class MicrophoneQueue(private val recorder: AudioRecorder, private val thread: CoroutineDispatcher?) {
    // Only what runs in turn touches these two.
    private var owner: Any? = null

    /** The sound of a microphone that is closed. Null as long as it is open. */
    private var kept: Heard? = NOTHING

    /** Whether the microphone opened. When it did not, nothing is left of [file]. */
    suspend fun open(owner: Any, file: File, onFrame: ((FloatArray) -> Unit)?): Boolean = inTurn {
        this.owner = owner
        kept = NOTHING
        begin(file, append = false, onFrame).also { if (!it) file.delete() }
    }

    /** Closes the microphone and keeps the sound, for [resume] or [close]. */
    suspend fun pause(owner: Any): Heard = inTurn { silence(owner) }

    /** Whether the microphone is open again. When it is not, the sound from before is still kept. */
    suspend fun resume(owner: Any): Boolean = inTurn {
        val before = kept
        when {
            owner != this.owner -> false
            before == null -> true
            else -> before.file != null && begin(before.file, append = true, onFrame = null)
        }
    }

    /** Ends the recording of [owner], paused or not, and hands its sound over. */
    suspend fun close(owner: Any): Heard = inTurn {
        silence(owner).also { if (owner == this.owner) kept = NOTHING }
    }

    private fun begin(file: File, append: Boolean, onFrame: ((FloatArray) -> Unit)?): Boolean = try {
        recorder.start(file, append, onFrame)
        kept = null
        true
    } catch (_: Throwable) {
        false
    }

    private fun silence(owner: Any): Heard {
        if (owner != this.owner) return NOTHING
        return kept ?: recorder.stop().let { (file, seconds) ->
            Heard(file, seconds, recorder.activeInputDeviceUid)
        }.also { kept = it }
    }

    /** Once asked it is done, also when nobody waits for the answer any more. */
    private suspend fun <T> inTurn(work: () -> T): T =
        if (thread == null) work() else withContext(NonCancellable + thread) { work() }

    private companion object {
        val NOTHING = Heard(null, 0.0, null)
    }
}
