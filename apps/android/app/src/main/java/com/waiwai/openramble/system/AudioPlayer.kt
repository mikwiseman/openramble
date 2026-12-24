package com.waiwai.openramble.system

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File

data class PlaybackState(
    val isPlaying: Boolean = false,
    val positionSec: Double = 0.0,
    val durationSec: Double = 0.0,
    val loadedFile: String? = null,
)

class AudioPlayer(
    private val context: Context,
    private val scope: CoroutineScope,
) {
    private val audio = context.getSystemService(AudioManager::class.java)
    private val speech = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    /** Music waits while a take plays, and a take stops for a call. */
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        .setAudioAttributes(speech)
        .setOnAudioFocusChangeListener { change -> if (change < 0) pause() }
        .build()

    /** Headphones pulled out: a dictation does not go on through the loudspeaker. */
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = pause()
    }
    private var heard = false

    private var player: MediaPlayer? = null

    /** A sound that is still being prepared, and where it is to begin. */
    private class Opening(val file: File, val player: MediaPlayer, var atSec: Double)
    private var opening: Opening? = null
    private var pollJob: Job? = null
    private var sliceStopAtSec: Double? = null

    private val _state = MutableStateFlow(PlaybackState())
    val state: StateFlow<PlaybackState> = _state.asStateFlow()

    fun toggle(file: File) {
        // Asked to play and then to stop, before there was a sound.
        if (opening?.file == file) return stop()
        val current = player
        if (current != null && _state.value.loadedFile == file.absolutePath) {
            if (current.isPlaying) {
                pause()
            } else {
                begin(current)
                startPolling()
                _state.value = _state.value.copy(isPlaying = true)
            }
            return
        }
        playFrom(file, 0.0)
    }

    private fun pause() {
        val current = player ?: return
        runCatching { current.pause() }
        stopPolling()
        end()
        _state.value = _state.value.copy(
            isPlaying = false,
            positionSec = runCatching { current.currentPosition / 1000.0 }.getOrDefault(_state.value.positionSec),
        )
    }

    private fun begin(player: MediaPlayer) {
        if (!heard) {
            heard = true
            audio.requestAudioFocus(focus)
            ContextCompat.registerReceiver(
                context,
                unplugged,
                IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        }
        player.start()
    }

    private fun end() {
        if (!heard) return
        heard = false
        audio.abandonAudioFocusRequest(focus)
        runCatching { context.unregisterReceiver(unplugged) }
    }

    fun playFrom(file: File, seconds: Double) {
        sliceStopAtSec = null
        playRange(file, seconds, stopAtSec = null)
    }

    /** Plays a bounded audio slice (used by Tap-Word Fix ~0.6 s padded preview) and auto-pauses at [endSec]. */
    fun playSlice(file: File, startSec: Double, endSec: Double) {
        playRange(file, startSec, stopAtSec = endSec.coerceAtLeast(startSec + 0.15))
    }

    private fun playRange(file: File, seconds: Double, stopAtSec: Double?) {
        sliceStopAtSec = stopAtSec
        val current = player
        if (current != null && _state.value.loadedFile == file.absolutePath) {
            val targetMs = (seconds * 1000.0).toInt().coerceIn(0, current.duration.coerceAtLeast(0))
            current.seekTo(targetMs)
            if (!current.isPlaying) {
                begin(current)
                startPolling()
            }
            _state.value = _state.value.copy(isPlaying = true, positionSec = targetMs / 1000.0)
            return
        }

        opening?.takeIf { it.file == file }?.let {
            it.atSec = seconds
            return
        }

        stop()
        sliceStopAtSec = stopAtSec
        val next = Opening(file, MediaPlayer(), seconds)
        opening = next
        try {
            next.player.setAudioAttributes(speech)
            next.player.setDataSource(file.absolutePath)
            next.player.setOnPreparedListener { if (opening === next) playOpened(next) }
            // A sound that cannot be opened is not played. What goes wrong later ends it like its last word.
            next.player.setOnErrorListener { _, _, _ -> (opening === next).also { if (it) stop() } }
            // A long file takes a while, in which the page would stand still.
            next.player.prepareAsync()
        } catch (_: Exception) {
            stop()
        }
    }

    private fun playOpened(opened: Opening) {
        val mp = opened.player
        try {
            val durSec = mp.duration / 1000.0
            val targetMs = (opened.atSec * 1000.0).toInt().coerceIn(0, mp.duration.coerceAtLeast(0))
            if (targetMs > 0) mp.seekTo(targetMs)
            mp.setOnCompletionListener {
                sliceStopAtSec = null
                stopPolling()
                end()
                _state.value = _state.value.copy(isPlaying = false, positionSec = 0.0)
            }
            begin(mp)
            opening = null
            player = mp
            _state.value = PlaybackState(
                isPlaying = true,
                positionSec = targetMs / 1000.0,
                durationSec = durSec,
                loadedFile = opened.file.absolutePath,
            )
            startPolling()
        } catch (_: Exception) {
            stop()
        }
    }

    fun seekTo(file: File, seconds: Double) {
        val current = player
        if (current != null && _state.value.loadedFile == file.absolutePath) {
            val targetMs = (seconds * 1000.0).toInt().coerceIn(0, current.duration.coerceAtLeast(0))
            current.seekTo(targetMs)
            _state.value = _state.value.copy(positionSec = targetMs / 1000.0)
        } else {
            playFrom(file, seconds)
        }
    }

    fun stop() {
        sliceStopAtSec = null
        stopPolling()
        opening?.let { runCatching { it.player.release() } }
        opening = null
        player?.let { mp ->
            runCatching { if (mp.isPlaying) mp.stop() }
            runCatching { mp.release() }
        }
        player = null
        end()
        _state.value = PlaybackState()
    }

    private fun startPolling() {
        pollJob?.cancel()
        pollJob = scope.launch {
            while (isActive) {
                val mp = player ?: break
                val playing = runCatching { mp.isPlaying }.getOrDefault(false)
                val pos = runCatching { mp.currentPosition / 1000.0 }.getOrDefault(0.0)
                val endCap = sliceStopAtSec
                if (playing && endCap != null && pos >= endCap) {
                    runCatching { mp.pause() }
                    sliceStopAtSec = null
                    end()
                    _state.value = _state.value.copy(isPlaying = false, positionSec = endCap)
                    break
                }
                _state.value = _state.value.copy(isPlaying = playing, positionSec = pos)
                if (!playing) break
                delay(40L)
            }
        }
    }

    private fun stopPolling() {
        pollJob?.cancel()
        pollJob = null
    }
}
