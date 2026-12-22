package com.waiwai.openramble.system

import android.annotation.SuppressLint
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRecordingConfiguration
import android.media.MediaRecorder
import java.io.Closeable
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.util.concurrent.atomic.AtomicBoolean
import com.waiwai.openramble.model.Loudness
import kotlin.concurrent.thread
import kotlin.math.min
import kotlin.math.sqrt

object WavFile {
    const val SAMPLE_RATE = 16_000
    const val CHANNELS = 1
    const val BITS_PER_SAMPLE = 16
    const val HEADER_BYTES = 44

    fun writeHeader(out: FileOutputStream, dataBytes: Long = 0L) {
        val header = buildHeader(dataBytes)
        out.write(header)
    }

    fun patchHeader(file: File, dataBytes: Long) {
        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(0)
            raf.write(buildHeader(dataBytes))
        }
    }

    fun buildHeader(dataBytes: Long): ByteArray {
        val byteRate = SAMPLE_RATE * CHANNELS * (BITS_PER_SAMPLE / 8)
        val blockAlign = CHANNELS * (BITS_PER_SAMPLE / 8)
        val clampedData = dataBytes.coerceAtMost(Int.MAX_VALUE.toLong() - 36L).toInt()
        val chunkSize = 36 + clampedData
        val buf = ByteBuffer.allocate(HEADER_BYTES).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("RIFF".toByteArray(Charsets.US_ASCII))
        buf.putInt(chunkSize)
        buf.put("WAVE".toByteArray(Charsets.US_ASCII))
        buf.put("fmt ".toByteArray(Charsets.US_ASCII))
        buf.putInt(16) // PCM fmt chunk size
        buf.putShort(1) // PCM format
        buf.putShort(CHANNELS.toShort())
        buf.putInt(SAMPLE_RATE)
        buf.putInt(byteRate)
        buf.putShort(blockAlign.toShort())
        buf.putShort(BITS_PER_SAMPLE.toShort())
        buf.put("data".toByteArray(Charsets.US_ASCII))
        buf.putInt(clampedData)
        return buf.array()
    }

    /** Writes [samples] of a sound file of any size, without holding more than a little of it. */
    class Writer(file: File, private val sampleRate: Int) : Closeable {
        private val out = FileOutputStream(file).also { writeHeader(it) }
        private val bytes = ByteBuffer.allocate(1 shl 16).order(ByteOrder.LITTLE_ENDIAN)
        private val ratio = sampleRate.toDouble() / SAMPLE_RATE
        private var previous = 0f
        private var heard = 0L
        private var written = 0L

        /** The arithmetic of [resampleLinear], one sample after another. */
        fun add(sample: Float) {
            if (sampleRate == SAMPLE_RATE) {
                write(sample)
            } else if (heard > 0) {
                val at = heard - 1
                while (true) {
                    val source = written * ratio
                    if (source >= heard) break
                    write(previous + (sample - previous) * (source - at).toFloat())
                }
            }
            previous = sample
            heard++
        }

        /** Ends the file, and returns how long it is in seconds. */
        fun finish(file: File): Double {
            if (heard > 0) {
                val length = (heard * SAMPLE_RATE / sampleRate).coerceAtLeast(1L)
                while (written < length) write(previous)
            }
            empty()
            out.close()
            patchHeader(file, written * 2)
            return written.toDouble() / SAMPLE_RATE
        }

        override fun close() = out.close()

        private fun write(sample: Float) {
            if (bytes.remaining() < 2) empty()
            bytes.putShort((sample.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
            written++
        }

        private fun empty() {
            out.write(bytes.array(), 0, bytes.position())
            bytes.clear()
        }
    }

    fun writePcm16(file: File, samples: ShortArray) {
        file.parentFile?.mkdirs()
        val dataBytes = samples.size.toLong() * 2L
        FileOutputStream(file).use { out ->
            writeHeader(out, dataBytes)
            val byteBuf = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            for (s in samples) byteBuf.putShort(s)
            out.write(byteBuf.array())
        }
    }

    /**
     * Writes [first], 0.4 s of silence and [second] into a new [destination], and returns where the
     * second part begins, in seconds. Both must be recordings of this app: 16 kHz mono 16-bit.
     */
    fun join(first: File, second: File, destination: File): Double {
        val a = pcmBytes(first)
        val b = pcmBytes(second)
        val seam = SAMPLE_RATE * 2 * 2 / 5
        val total = a + seam + b
        require(total <= Int.MAX_VALUE - HEADER_BYTES) { "the joined recording would be too long" }
        FileOutputStream(destination).use { out ->
            writeHeader(out, total)
            copyPcm(first, a, out)
            out.write(ByteArray(seam))
            copyPcm(second, b, out)
            out.fd.sync()
        }
        return (a + seam) / (SAMPLE_RATE * 2.0)
    }

    /**
     * Writes the true length into a recording that was cut off before its end, and returns how long it is in
     * seconds. `null` when the file is not a recording of this app.
     */
    fun repair(file: File): Double? = runCatching {
        val bytes = pcmBytes(file)
        patchHeader(file, bytes)
        bytes / (SAMPLE_RATE * 2.0)
    }.getOrNull()

    private fun pcmBytes(file: File): Long {
        val header = FileInputStream(file).use { input ->
            ByteArray(HEADER_BYTES).also { require(input.read(it) == HEADER_BYTES) { "no sound in the recording" } }
        }
        val own = buildHeader(0)
        // Everything but the two lengths, which an interrupted recording can have wrong.
        for (i in 0 until 40) if (i !in 4..7) require(header[i] == own[i]) { "not a recording of this app" }
        return (file.length() - HEADER_BYTES) / 2 * 2
    }

    private fun copyPcm(file: File, count: Long, out: FileOutputStream) {
        RandomAccessFile(file, "r").use { input ->
            input.seek(HEADER_BYTES.toLong())
            val buffer = ByteArray(1 shl 16)
            var left = count
            while (left > 0) {
                val read = input.read(buffer, 0, min(left, buffer.size.toLong()).toInt())
                check(read > 0) { "the recording ended early" }
                out.write(buffer, 0, read)
                left -= read
            }
        }
    }

    fun writeFloats(file: File, samples: FloatArray) {
        Writer(file, SAMPLE_RATE).use { out ->
            for (sample in samples) out.add(sample)
            out.finish(file)
        }
    }

    /**
     * Reads a 16 kHz mono 16-bit PCM WAV (or parses RIFF chunks cleanly) into [-1, 1] floats.
     */
    fun readAsFloats(file: File, maxSamples: Int = Int.MAX_VALUE): FloatArray {
        if (file.length() < HEADER_BYTES) return FloatArray(0)
        // Mapped, not read: an hour of sound has 115 MB, and the numbers made of it need the memory.
        val bb = FileInputStream(file).channel.use { it.map(FileChannel.MapMode.READ_ONLY, 0L, it.size()) }
            .order(ByteOrder.LITTLE_ENDIAN)
        fun name(at: Int) = String(CharArray(4) { bb.get(at + it).toInt().toChar() })
        val fileSize = bb.capacity()
        if (name(0) != "RIFF") return FloatArray(0)
        var pos = 12
        var channels = 1
        var sampleRate = SAMPLE_RATE
        var bitsPerSample = 16
        var audioFormat = 1
        var dataStart = -1
        var dataLength = 0

        while (pos + 8 <= fileSize) {
            val id = name(pos)
            val size = bb.getInt(pos + 4)
            val bodyStart = pos + 8
            if (size < 0 || bodyStart > fileSize) break
            val available = min(size, fileSize - bodyStart)
            when (id) {
                "fmt " -> if (available >= 16) {
                    audioFormat = bb.getShort(bodyStart).toInt() and 0xFFFF
                    channels = (bb.getShort(bodyStart + 2).toInt() and 0xFFFF).coerceAtLeast(1)
                    sampleRate = bb.getInt(bodyStart + 4).coerceAtLeast(1)
                    bitsPerSample = bb.getShort(bodyStart + 14).toInt() and 0xFFFF
                }
                "data" -> {
                    dataStart = bodyStart
                    dataLength = available
                    break
                }
            }
            pos = bodyStart + size + (size and 1)
        }
        if (dataStart < 0 || dataLength <= 0) return FloatArray(0)

        val mono = when {
            audioFormat == 1 && bitsPerSample == 16 -> {
                val frameBytes = channels * 2
                val frames = dataLength / frameBytes
                FloatArray(frames) { f ->
                    var sum = 0f
                    val base = dataStart + f * frameBytes
                    for (c in 0 until channels) {
                        sum += bb.getShort(base + c * 2) / 32768f
                    }
                    sum / channels
                }
            }
            audioFormat == 3 && bitsPerSample == 32 -> {
                val frameBytes = channels * 4
                val frames = dataLength / frameBytes
                FloatArray(frames) { f ->
                    var sum = 0f
                    val base = dataStart + f * frameBytes
                    for (c in 0 until channels) {
                        sum += bb.getFloat(base + c * 4)
                    }
                    sum / channels
                }
            }
            else -> return FloatArray(0)
        }

        val resampled = if (sampleRate == SAMPLE_RATE) mono else resampleLinear(mono, sampleRate, SAMPLE_RATE)
        return if (resampled.size > maxSamples) resampled.copyOf(maxSamples) else resampled
    }

    fun resampleLinear(input: FloatArray, fromRate: Int, toRate: Int): FloatArray {
        if (input.isEmpty() || fromRate == toRate) return input
        val outLen = ((input.size.toLong() * toRate) / fromRate).toInt().coerceAtLeast(1)
        val out = FloatArray(outLen)
        val ratio = fromRate.toDouble() / toRate.toDouble()
        val lastIdx = input.lastIndex
        for (i in 0 until outLen) {
            val src = i * ratio
            val i0 = src.toInt().coerceIn(0, lastIdx)
            val i1 = (i0 + 1).coerceAtMost(lastIdx)
            val frac = (src - i0).toFloat()
            out[i] = input[i0] + (input[i1] - input[i0]) * frac
        }
        return out
    }
}

/** Why a recording ended. */
internal enum class CaptureEnd {
    /** The person ended it. */
    STOPPED,

    /** A call or another app took the microphone, or it is gone. */
    MICROPHONE_STOPPED,
    NO_SPACE,
}

/**
 * Streams 16 kHz mono 16-bit PCM directly from the microphone into a WAV file
 * while exposing live normalized speech level and lock-free tail snapshots for
 * real-time rolling preview transcription.
 */
class AudioRecorder {
    private val recording = AtomicBoolean(false)
    private var worker: Thread? = null
    private var audioRecord: AudioRecord? = null
    private var outputFile: File? = null

    @Volatile
    private var currentLevel: Float = 0f

    @Volatile
    private var totalSamplesWritten: Long = 0L

    @Volatile
    var activeInputDeviceUid: String? = null
        private set

    @Volatile
    var activeInputDeviceName: String? = null
        private set

    /** Android hands this app only silence: a call or another app has the microphone. */
    @Volatile
    private var silenced = false

    /** Why the recording ended by itself, until the next one starts. */
    @Volatile
    internal var brokenOff: CaptureEnd? = null
        private set

    private val silence = object : AudioManager.AudioRecordingCallback() {
        override fun onRecordingConfigChanged(configs: List<AudioRecordingConfiguration>) {
            if (configs.any { it.isClientSilenced }) silenced = true
        }
    }

    private val ringLock = Any()
    private val previewRing = FloatArray(WavFile.SAMPLE_RATE * 25) // last 25 seconds for live preview
    private var ringWritePos = 0
    private var ringCount = 0

    val isRecording: Boolean
        get() = recording.get()

    val durationSeconds: Double
        get() = totalSamplesWritten.toDouble() / WavFile.SAMPLE_RATE.toDouble()

    fun level(): Float = currentLevel

    fun recentSamples(maxSeconds: Int = 20): FloatArray = synchronized(ringLock) {
        val want = min(ringCount, maxSeconds * WavFile.SAMPLE_RATE)
        if (want <= 0) return FloatArray(0)
        val out = FloatArray(want)
        val start = (ringWritePos - want + previewRing.size) % previewRing.size
        val firstPart = min(want, previewRing.size - start)
        System.arraycopy(previewRing, start, out, 0, firstPart)
        if (firstPart < want) {
            System.arraycopy(previewRing, 0, out, firstPart, want - firstPart)
        }
        out
    }

    @SuppressLint("MissingPermission")
    fun start(
        destination: File,
        append: Boolean = false,
        onFrame: ((FloatArray) -> Unit)? = null,
    ) {
        if (recording.get()) return
        destination.parentFile?.mkdirs()

        val minBuf = AudioRecord.getMinBufferSize(
            WavFile.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        val bufferSize = maxOf(minBuf * 2, 8192)

        val record = createAudioRecord(bufferSize)
            ?: throw IllegalStateException("Microphone is unavailable on this device.")

        synchronized(ringLock) {
            ringWritePos = 0
            ringCount = 0
        }
        val previousBytes = if (append) {
            require(destination.isFile && destination.length() >= WavFile.HEADER_BYTES)
            destination.length() - WavFile.HEADER_BYTES
        } else 0L
        totalSamplesWritten = previousBytes / 2
        currentLevel = 0f
        activeInputDeviceUid = null
        activeInputDeviceName = null
        outputFile = destination
        audioRecord = record
        silenced = false
        brokenOff = null
        try {
            record.startRecording()
            check(record.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "the microphone did not start" }
            record.registerAudioRecordingCallback({ it.run() }, silence)
        } catch (failure: Throwable) {
            record.release()
            audioRecord = null
            throw failure
        }
        recording.set(true)
        activeInputDeviceUid = formatRoutedDevice(record)
        activeInputDeviceName = formatRoutedDeviceName(record)
        worker = thread(name = "openramble-audio-capture", isDaemon = true) {
            captureLoop(record, destination, previousBytes, onFrame)
        }
    }

    private fun formatRoutedDevice(record: AudioRecord): String? {
        val device = runCatching { record.routedDevice }.getOrNull() ?: return null
        val address = runCatching { device.address }.getOrNull().orEmpty()
            .ifBlank { formatRoutedDeviceName(record).orEmpty() }
        return "${device.type}:${device.id}:$address"
    }

    private fun formatRoutedDeviceName(record: AudioRecord): String? {
        val device = runCatching { record.routedDevice }.getOrNull() ?: return null
        if (device.type == AudioDeviceInfo.TYPE_BUILTIN_MIC) return null
        return runCatching { device.productName?.toString()?.trim() }
            .getOrNull()
            ?.takeIf { it.isNotEmpty() }
    }

    @SuppressLint("MissingPermission")
    private fun createAudioRecord(bufferSize: Int): AudioRecord? {
        for (source in intArrayOf(MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC)) {
            val rec = runCatching {
                AudioRecord(
                    source,
                    WavFile.SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    bufferSize,
                )
            }.getOrNull()
            if (rec != null && rec.state == AudioRecord.STATE_INITIALIZED) {
                return rec
            }
            rec?.release()
        }
        return null
    }

    private fun captureLoop(
        record: AudioRecord,
        destination: File,
        previousBytes: Long,
        onFrame: ((FloatArray) -> Unit)?,
    ) {
        val end = try {
            capture(
                read = { record.read(it, 0, it.size) },
                destination = destination,
                previousBytes = previousBytes,
                running = { recording.get() && !silenced },
                onSound = { samples, count -> heard(record, samples, count, onFrame) },
            )
        } finally {
            runCatching { record.unregisterAudioRecordingCallback(silence) }
            runCatching { record.stop() }
            runCatching { record.release() }
            currentLevel = 0f
        }
        // Nobody asked for the end, so whoever waits is told why it came.
        if (recording.get()) {
            brokenOff = if (end == CaptureEnd.STOPPED) CaptureEnd.MICROPHONE_STOPPED else end
            recording.set(false)
        }
    }

    private fun heard(record: AudioRecord, samples: ShortArray, count: Int, onFrame: ((FloatArray) -> Unit)?) {
        if (activeInputDeviceUid == null) {
            activeInputDeviceUid = formatRoutedDevice(record)
            activeInputDeviceName = formatRoutedDeviceName(record)
        }
        val floats = FloatArray(count) { i -> samples[i] / 32768f }
        var sumSq = 0.0
        synchronized(ringLock) {
            for (f in floats) {
                sumSq += (f * f).toDouble()
                previewRing[ringWritePos] = f
                ringWritePos = (ringWritePos + 1) % previewRing.size
                if (ringCount < previewRing.size) ringCount++
            }
        }
        totalSamplesWritten += count
        onFrame?.invoke(floats)
        currentLevel = Loudness.of(sqrt(sumSq / count))
    }

    fun stop(): Pair<File?, Double> {
        recording.set(false)
        worker?.join(3_000L)
        worker = null
        audioRecord = null
        val file = outputFile
        val dur = durationSeconds
        outputFile = null
        return file to dur
    }

    fun discard() {
        val (file, _) = stop()
        file?.delete()
    }

    companion object {
        /** So many empty answers in a row, 20 ms apart, are a microphone that is gone. */
        private const val EMPTY_READS = 50

        /**
         * Writes what [read] hears into [destination] while [running], and says why it ended. However it
         * ends, the file is a whole recording of everything heard until then.
         */
        internal fun capture(
            read: (ShortArray) -> Int,
            destination: File,
            previousBytes: Long,
            running: () -> Boolean,
            onSound: (ShortArray, Int) -> Unit,
            pause: () -> Unit = { Thread.sleep(20L) },
        ): CaptureEnd {
            val samples = ShortArray(1600) // 100 ms chunks at 16 kHz
            val bytes = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            var end = CaptureEnd.STOPPED
            var empty = 0
            try {
                FileOutputStream(destination, previousBytes > 0).use { out ->
                    if (previousBytes == 0L) WavFile.writeHeader(out, 0L)
                    while (running()) {
                        val count = read(samples)
                        if (count == 0 && ++empty < EMPTY_READS) {
                            pause()
                            continue
                        }
                        if (count <= 0) {
                            end = CaptureEnd.MICROPHONE_STOPPED
                            break
                        }
                        empty = 0
                        bytes.clear()
                        for (i in 0 until count) bytes.putShort(samples[i])
                        out.write(bytes.array(), 0, count * 2)
                        onSound(samples, count)
                    }
                }
            } catch (_: IOException) {
                end = CaptureEnd.NO_SPACE
            }
            // The header has its place in the file already, so this needs no room.
            WavFile.repair(destination)
            return end
        }
    }
}
