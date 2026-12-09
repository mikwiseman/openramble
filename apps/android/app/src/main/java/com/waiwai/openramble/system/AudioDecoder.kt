package com.waiwai.openramble.system

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import com.waiwai.openramble.model.TakeFailure
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** A file that cannot become a take, with the reason as a kind and not as a sentence. */
class AudioImportException(val failure: TakeFailure) : IOException(failure.name) {
    companion object {
        /** The reason behind any failure of an import; one the decoder did not name is an unreadable file. */
        fun failureOf(error: Throwable): TakeFailure =
            (error as? AudioImportException)?.failure ?: TakeFailure.FILE_UNREADABLE
    }
}

/**
 * Decodes any local audio or video URI (OGG/Opus voice messages from Telegram or
 * WhatsApp, M4A, MP3, WAV, MP4, WebM) strictly on-device into a 16 kHz mono WAV.
 */
object AudioDecoder {
    suspend fun decodeToWav16k(
        context: Context,
        uri: Uri,
        destinationWav: File,
    ): Double = withContext(Dispatchers.IO) {
        val scheme = uri.scheme?.lowercase()
        if (scheme != "content" && scheme != "file") {
            throw AudioImportException(TakeFailure.FILE_NOT_ON_PHONE)
        }

        // Fast path: if it is already a standard WAV file, decode directly via WavFile.
        val tempCopy = File.createTempFile("openramble-import-", ".tmp", context.cacheDir)
        try {
            context.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(tempCopy).use { output -> input.copyTo(output) }
            } ?: throw AudioImportException(TakeFailure.FILE_UNREADABLE)

            val wavFloats = WavFile.readAsFloats(tempCopy)
            if (wavFloats.isNotEmpty()) {
                WavFile.writeFloats(destinationWav, wavFloats)
                return@withContext wavFloats.size.toDouble() / WavFile.SAMPLE_RATE.toDouble()
            }

            val samples = decodeWithMediaCodec(tempCopy)
            if (samples.isEmpty()) {
                throw AudioImportException(TakeFailure.FILE_NO_SOUND)
            }
            WavFile.writeFloats(destinationWav, samples)
            samples.size.toDouble() / WavFile.SAMPLE_RATE.toDouble()
        } finally {
            tempCopy.delete()
        }
    }

    private fun decodeWithMediaCodec(file: File): FloatArray {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            var audioTrack = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val trackFormat = extractor.getTrackFormat(i)
                val mime = trackFormat.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrack = i
                    format = trackFormat
                    break
                }
            }
            if (audioTrack < 0 || format == null) {
                throw AudioImportException(TakeFailure.FILE_NO_SOUND)
            }

            extractor.selectTrack(audioTrack)
            val mime = format.getString(MediaFormat.KEY_MIME)!!
            var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channelCount = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)

            val codec = MediaCodec.createDecoderByType(mime)
            val pcmOut = ByteArrayOutputStream()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false

            try {
                codec.configure(format, null, null, 0)
                codec.start()

                while (!outputDone) {
                    if (!inputDone) {
                        val inIdx = codec.dequeueInputBuffer(10_000L)
                        if (inIdx >= 0) {
                            val inBuf = codec.getInputBuffer(inIdx)!!
                            val sampleSize = extractor.readSampleData(inBuf, 0)
                            if (sampleSize < 0) {
                                codec.queueInputBuffer(
                                    inIdx,
                                    0,
                                    0,
                                    0L,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                )
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(inIdx, 0, sampleSize, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }

                    val outIdx = codec.dequeueOutputBuffer(info, 10_000L)
                    when {
                        outIdx >= 0 -> {
                            val outBuf = codec.getOutputBuffer(outIdx)
                            if (outBuf != null && info.size > 0) {
                                outBuf.position(info.offset)
                                outBuf.limit(info.offset + info.size)
                                val chunk = ByteArray(info.size)
                                outBuf.get(chunk)
                                pcmOut.write(chunk)
                            }
                            codec.releaseOutputBuffer(outIdx, false)
                            if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                outputDone = true
                            }
                        }
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val outFormat = codec.outputFormat
                            if (outFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                sampleRate = outFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            }
                            if (outFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                channelCount = outFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
                            }
                        }
                    }
                }
            } finally {
                runCatching { codec.stop() }
                runCatching { codec.release() }
            }

            val raw = pcmOut.toByteArray()
            if (raw.size < 2) return FloatArray(0)
            val bb = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN)
            val frameBytes = channelCount * 2
            val frames = raw.size / frameBytes
            val mono = FloatArray(frames) { f ->
                var sum = 0f
                val base = f * frameBytes
                for (c in 0 until channelCount) {
                    sum += bb.getShort(base + c * 2) / 32768f
                }
                sum / channelCount
            }
            return if (sampleRate == WavFile.SAMPLE_RATE) {
                mono
            } else {
                WavFile.resampleLinear(mono, sampleRate, WavFile.SAMPLE_RATE)
            }
        } finally {
            runCatching { extractor.release() }
        }
    }
}
