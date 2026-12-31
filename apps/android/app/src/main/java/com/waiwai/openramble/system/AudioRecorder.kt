package com.waiwai.openramble.system

import android.annotation.SuppressLint
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRecordingConfiguration
import android.media.MediaRecorder
import android.os.SystemClock
import java.io.Closeable
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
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

        /** Goes from one sample to the next in a straight line, where the rate is another one. */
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

    /**
     * Reads a WAV file a stretch at a time, as one channel of [-1, 1], so that its length does not matter:
     * the recordings of this app, and files of 16-bit or float samples at any rate.
     */
    class Reader private constructor(
        private val file: RandomAccessFile,
        val sampleRate: Int,
        private val channels: Int,
        private val float: Boolean,
        private val start: Long,
        /** How many samples there are, whatever the number of channels. */
        val samples: Int,
    ) : Closeable {
        private val frameBytes = channels * if (float) 4 else 2

        private val bytes = ByteBuffer.allocate((1 shl 14) * frameBytes).order(ByteOrder.LITTLE_ENDIAN)

        /** The samples from [from] to [to], which is not one of them. */
        fun read(from: Int, to: Int): FloatArray {
            val out = FloatArray(to - from)
            var at = 0
            each(from, to) { out[at++] = it }
            return out
        }

        /** How loud it is from [from] to [to]: the mean of the squares of the samples. */
        fun power(from: Int, to: Int): Double {
            var sum = 0.0
            each(from, to) { sum += it.toDouble() * it }
            return sum / (to - from)
        }

        private inline fun each(from: Int, to: Int, hear: (Float) -> Unit) {
            file.seek(start + from.toLong() * frameBytes)
            var left = to - from
            while (left > 0) {
                val count = min(left, 1 shl 14)
                file.readFully(bytes.array(), 0, count * frameBytes)
                bytes.clear()
                repeat(count) {
                    var sum = 0f
                    repeat(channels) { sum += if (float) bytes.getFloat() else bytes.getShort() / 32768f }
                    hear(sum / channels)
                }
                left -= count
            }
        }

        /** Hands everything from [from] on to [hear], a second at a time. */
        inline fun forEachSecond(from: Int = 0, hear: (FloatArray) -> Unit) {
            for (at in from until samples step sampleRate) hear(read(at, min(at + sampleRate, samples)))
        }

        override fun close() = file.close()

        companion object {
            /** Null when [file] is not a WAV file of a kind that can be read here. */
            fun open(file: File): Reader? {
                val input = RandomAccessFile(file, "r")
                val reader = runCatching { read(input) }.getOrNull()
                if (reader == null) input.close()
                return reader
            }

            private fun read(input: RandomAccessFile): Reader? {
                fun header(at: Long, count: Int): ByteBuffer? {
                    if (at + count > input.length()) return null
                    input.seek(at)
                    return ByteBuffer.wrap(ByteArray(count).also(input::readFully)).order(ByteOrder.LITTLE_ENDIAN)
                }
                fun ByteBuffer.name() = String(array(), 0, 4, Charsets.US_ASCII)
                if (header(0L, 12)?.name() != "RIFF") return null
                var at = 12L
                var format: ByteBuffer? = null
                while (true) {
                    val chunk = header(at, 8) ?: return null
                    val size = chunk.getInt(4)
                    val body = at + 8
                    if (chunk.name() == "data") {
                        val kind = format?.getShort(0)?.toInt()
                        val bits = format?.getShort(14)?.toInt()
                        val float = kind == 3 && bits == 32
                        if (!float && !(kind == 1 && bits == 16)) return null
                        val channels = (format!!.getShort(2).toInt() and 0xFFFF).coerceAtLeast(1)
                        // A file that was cut off or is a stream can say that it is empty, or endless.
                        val left = input.length() - body
                        val bytes = if (size > 0) min(size.toLong(), left) else left
                        val samples = (bytes / (channels * if (float) 4 else 2)).coerceAtMost(Int.MAX_VALUE.toLong())
                        return Reader(input, format.getInt(4).coerceAtLeast(1), channels, float, body, samples.toInt())
                    }
                    if (size < 0) return null
                    if (chunk.name() == "fmt ") format = header(body, 16)
                    at = body + size + (size and 1)
                }
            }
        }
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
open class AudioRecorder {
    private val recording = AtomicBoolean(false)
    private val recordLock = Any()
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

    /** Since when Android hands this app only silence, because a call or another app has the microphone. 0 if it does not. */
    @Volatile
    private var awaySince = 0L

    /** For how long the microphone has been with a call or another app. 0 while it hears. */
    internal open val awayMs: Long
        get() = awaySince.let { if (it == 0L) 0L else (SystemClock.elapsedRealtime() - it).coerceAtLeast(1L) }

    /** Why the recording ended by itself, until the next one starts. */
    @Volatile
    internal open var brokenOff: CaptureEnd? = null

    private val silence = object : AudioManager.AudioRecordingCallback() {
        override fun onRecordingConfigChanged(configs: List<AudioRecordingConfiguration>) =
            silenced(configs.any { it.isClientSilenced })
    }

    private fun silenced(isSilenced: Boolean) {
        if (!isSilenced) awaySince = 0L else if (awaySince == 0L) awaySince = SystemClock.elapsedRealtime()
    }

    private val ringLock = Any()
    private val previewRing = FloatArray(WavFile.SAMPLE_RATE * 25) // last 25 seconds for live preview
    private var ringWritePos = 0
    private var ringCount = 0
    @Volatile
    private var ringSession = 0L

    private fun clearPreviewRing(session: Long? = null) {
        synchronized(ringLock) {
            if (session != null && session != ringSession) return
            previewRing.fill(0f)
            ringWritePos = 0
            ringCount = 0
        }
    }

    /** Erases buffered preview samples once no capture is active. */
    internal fun clearPreviewIfIdle() {
        synchronized(ringLock) {
            if (recording.get()) return
            previewRing.fill(0f)
            ringWritePos = 0
            ringCount = 0
        }
    }

    open val isRecording: Boolean
        get() = recording.get()

    open val durationSeconds: Double
        get() = totalSamplesWritten.toDouble() / WavFile.SAMPLE_RATE.toDouble()

    fun level(): Float = currentLevel

    open fun recentSamples(maxSeconds: Int = 20): FloatArray = synchronized(ringLock) {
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
    open fun start(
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

        val session = synchronized(ringLock) {
            previewRing.fill(0f)
            ringWritePos = 0
            ringCount = 0
            ++ringSession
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
        synchronized(recordLock) { audioRecord = record }
        awaySince = 0L
        brokenOff = null
        try {
            record.startRecording()
            check(record.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "the microphone did not start" }
            record.registerAudioRecordingCallback({ it.run() }, silence)
            // During a call it begins like that, and nothing changes that Android would tell.
            if (record.activeRecordingConfiguration?.isClientSilenced == true) silenced(true)
        } catch (failure: Throwable) {
            synchronized(recordLock) {
                if (audioRecord === record) audioRecord = null
            }
            record.release()
            throw failure
        }
        recording.set(true)
        activeInputDeviceUid = formatRoutedDevice(record)
        activeInputDeviceName = formatRoutedDeviceName(record)
        worker = thread(name = "openramble-audio-capture", isDaemon = true) {
            captureLoop(record, destination, previousBytes, session, onFrame)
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
        session: Long,
        onFrame: ((FloatArray) -> Unit)?,
    ) {
        val end = try {
            capture(
                read = { record.read(it, 0, it.size) },
                destination = destination,
                previousBytes = previousBytes,
                running = { recording.get() && session == ringSession },
                isAway = { awaySince != 0L },
                onSound = { samples, count -> heard(record, samples, count, session, onFrame) },
            )
        } finally {
            synchronized(recordLock) {
                if (audioRecord === record) audioRecord = null
                runCatching { record.unregisterAudioRecordingCallback(silence) }
                runCatching { record.stop() }
                runCatching { record.release() }
            }
            currentLevel = 0f
            clearPreviewRing(session)
        }
        // Nobody asked for the end, so whoever waits is told why it came.
        if (recording.get() && session == ringSession) {
            brokenOff = if (end == CaptureEnd.STOPPED) CaptureEnd.MICROPHONE_STOPPED else end
            recording.set(false)
        }
    }

    private fun heard(
        record: AudioRecord,
        samples: ShortArray,
        count: Int,
        session: Long,
        onFrame: ((FloatArray) -> Unit)?,
    ) {
        if (activeInputDeviceUid == null) {
            activeInputDeviceUid = formatRoutedDevice(record)
            activeInputDeviceName = formatRoutedDeviceName(record)
        }
        val floats = FloatArray(count) { i -> samples[i] / 32768f }
        var sumSq = 0.0
        synchronized(ringLock) {
            if (session != ringSession) return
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

    open fun stop(): Pair<File?, Double> {
        val session = ringSession
        recording.set(false)
        synchronized(recordLock) {
            runCatching { audioRecord?.stop() }
        }
        worker?.join(3_000L)
        worker = null
        synchronized(recordLock) {
            audioRecord = null
        }
        val file = outputFile
        val dur = durationSeconds
        outputFile = null
        clearPreviewRing(session)
        return file to dur
    }

    companion object {
        /** So many empty answers in a row, 20 ms apart, are a microphone that is gone. */
        private const val EMPTY_READS = 50

        /**
         * Writes what [read] hears into [destination] while [running], and says why it ended. However it
         * ends, the file is a whole recording of everything heard until then. While the microphone [isAway]
         * the silence Android hands out instead is left out, and nothing else: it says so a moment too late
         * at both ends.
         */
        internal fun capture(
            read: (ShortArray) -> Int,
            destination: File,
            previousBytes: Long,
            running: () -> Boolean,
            onSound: (ShortArray, Int) -> Unit,
            isAway: () -> Boolean = { false },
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
                        if (count <= 0 && !running()) break
                        val away = isAway()
                        if (count == 0 && (away || ++empty < EMPTY_READS)) {
                            pause()
                            continue
                        }
                        if (count <= 0) {
                            end = CaptureEnd.MICROPHONE_STOPPED
                            break
                        }
                        empty = 0
                        if (away && (0 until count).all { samples[it] == 0.toShort() }) continue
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
