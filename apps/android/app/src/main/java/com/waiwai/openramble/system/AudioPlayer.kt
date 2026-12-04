package com.waiwai.openramble.system

import android.media.MediaPlayer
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
    private val scope: CoroutineScope,
) {
    private var player: MediaPlayer? = null
    private var pollJob: Job? = null

    private val _state = MutableStateFlow(PlaybackState())
    val state: StateFlow<PlaybackState> = _state.asStateFlow()

    fun toggle(file: File) {
        val current = player
        if (current != null && _state.value.loadedFile == file.absolutePath) {
            if (current.isPlaying) {
                current.pause()
                stopPolling()
                _state.value = _state.value.copy(
                    isPlaying = false,
                    positionSec = current.currentPosition / 1000.0,
                )
            } else {
                current.start()
                startPolling()
                _state.value = _state.value.copy(isPlaying = true)
            }
            return
        }
        playFrom(file, 0.0)
    }

    fun playFrom(file: File, seconds: Double) {
        val current = player
        if (current != null && _state.value.loadedFile == file.absolutePath) {
            val targetMs = (seconds * 1000.0).toInt().coerceIn(0, current.duration.coerceAtLeast(0))
            current.seekTo(targetMs)
            if (!current.isPlaying) {
                current.start()
                startPolling()
            }
            _state.value = _state.value.copy(isPlaying = true, positionSec = targetMs / 1000.0)
            return
        }

        stop()
        val mp = MediaPlayer()
        try {
            mp.setDataSource(file.absolutePath)
            mp.prepare()
            val durSec = mp.duration / 1000.0
            val targetMs = (seconds * 1000.0).toInt().coerceIn(0, mp.duration.coerceAtLeast(0))
            if (targetMs > 0) mp.seekTo(targetMs)
            mp.setOnCompletionListener {
                stopPolling()
                _state.value = _state.value.copy(isPlaying = false, positionSec = 0.0)
            }
            mp.start()
            player = mp
            _state.value = PlaybackState(
                isPlaying = true,
                positionSec = targetMs / 1000.0,
                durationSec = durSec,
                loadedFile = file.absolutePath,
            )
            startPolling()
        } catch (_: Exception) {
            runCatching { mp.release() }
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
        stopPolling()
        player?.let { mp ->
            runCatching { if (mp.isPlaying) mp.stop() }
            runCatching { mp.release() }
        }
        player = null
        _state.value = PlaybackState()
    }

    private fun startPolling() {
        pollJob?.cancel()
        pollJob = scope.launch {
            while (isActive) {
                val mp = player ?: break
                val playing = runCatching { mp.isPlaying }.getOrDefault(false)
                val pos = runCatching { mp.currentPosition / 1000.0 }.getOrDefault(0.0)
                _state.value = _state.value.copy(isPlaying = playing, positionSec = pos)
                if (!playing) break
                delay(50L)
            }
        }
    }

    private fun stopPolling() {
        pollJob?.cancel()
        pollJob = null
    }
}
