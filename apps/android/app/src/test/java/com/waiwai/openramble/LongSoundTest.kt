package com.waiwai.openramble

import com.waiwai.openramble.engine.NativeTimedWord
import com.waiwai.openramble.model.FollowedVoice
import com.waiwai.openramble.model.LongSound
import com.waiwai.openramble.system.WavFile
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sin

/** A recording is written down from its file, so it can be longer than the memory of the phone. */
class LongSoundTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @Before
    fun loadsTheLibraryOfThisComputer() {
        val library = File("../native/target/debug").listFiles { file -> file.name.startsWith("libopenramble_android.") }
            .orEmpty().firstOrNull { it.extension == "so" || it.extension == "dylib" }
        assumeTrue("cargo build in apps/android/native first", library != null)
        System.load(library!!.absolutePath)
        // The app loads it by name, which only a phone can.
        Class.forName("com.waiwai.openramble.engine.NativeBridge").getDeclaredField("loaded").apply {
            isAccessible = true
            setBoolean(null, true)
        }
    }

    /** Someone says something for seven seconds, and nothing for the next. */
    private fun speech(minutes: Int): File = tmp.newFile("$minutes.wav").also { file ->
        val round = ByteBuffer.allocate(ROUND * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until ROUND) round.putShort(if (i < SPOKEN) (sin(i * 0.2) * 9_000).toInt().toShort() else 0)
        FileOutputStream(file).use { out ->
            val times = minutes * 60 * RATE / ROUND
            WavFile.writeHeader(out, times.toLong() * ROUND * 2)
            repeat(times) { out.write(round.array()) }
        }
    }

    @Test
    fun threeHoursAreWrittenDownWithoutBeingInMemory() = runBlocking {
        val file = speech(minutes = 180)
        LongSound(WavFile.Reader.open(file)!!).use { sound ->
            assertEquals(180L * 60 * RATE, sound.samples.toLong())
            assertTrue("with so much memory this proves nothing", sound.samples * 4L > Runtime.getRuntime().maxMemory())
            var at = 0
            var longestStretch = 0
            sound.pieces(0, follow = { heard ->
                longestStretch = maxOf(longestStretch, heard.size)
                FloatArray(1) to FloatArray(heard.size / 1280 * 4)
            }) { piece ->
                assertEquals("nothing is left out", at, piece.from)
                assertEquals(piece.to - piece.from, piece.samples.size)
                assertTrue(piece.samples.size <= 30 * RATE)
                assertTrue("cut in a pause", piece.to == sound.samples || piece.to % ROUND >= SPOKEN)
                assertTrue(piece.voiceOverTime!!.size / 4 in piece.samples.size / 1280..piece.samples.size / 1280 + 2)
                at = piece.to
            }
            assertEquals(sound.samples, at)
            assertTrue(longestStretch in 9 * 60 * RATE..10 * 60 * RATE)
            assertEquals(1f, sound.quietGain(), 0f)
        }
        file.delete()
        Unit
    }

    @Test
    fun theEndIsJudgedWithTheTwoSecondsBeforeIt() = runBlocking {
        LongSound(WavFile.Reader.open(speech(minutes = 1))!!).use { sound ->
            var heard = FloatArray(0) to 0
            suspend fun ask(from: Int) = sound.isQuietFrom(from) { samples, cut -> heard = samples to cut; true }
            assertTrue(ask(sound.samples - RATE))
            assertArrayEquals(sound.read(sound.samples - 3 * RATE, sound.samples), heard.first, 0f)
            assertEquals(2 * RATE, heard.second)
            assertTrue("there is less before it", ask(RATE))
            assertEquals(RATE, heard.second)
            assertTrue("nothing is left", ask(sound.samples))
            assertFalse("not of this recording", ask(sound.samples + 1))
        }
    }

    @Test
    fun anOrdinaryDictationIsHeardWhole() = runBlocking {
        LongSound(WavFile.Reader.open(speech(minutes = 2))!!).use { sound ->
            val heard = mutableListOf<Int>()
            val pieces = mutableListOf<IntRange>()
            sound.pieces(90 * RATE, follow = { heard += it.size; null }) { pieces += it.from until it.to }
            assertEquals(listOf(sound.samples), heard)
            assertEquals(90 * RATE, pieces.first().first)
            assertEquals(sound.samples - 1, pieces.last().last)

            val words = listOf(NativeTimedWord("hello", 1_000, 1_500))
            val kept = sound.follow("Hello.", words) { raw, its, samples ->
                assertEquals(sound.samples, samples.size)
                FollowedVoice(raw, its)
            }
            assertEquals(FollowedVoice("Hello.", words), kept)
        }
    }

    @Test
    fun voiceLockListensToALongOneAStretchAtATime() = runBlocking {
        LongSound(WavFile.Reader.open(speech(minutes = 10))!!, stretch = 60 * RATE).use { sound ->
            // A word every ten seconds, and a long silence from the third minute to the seventh.
            val words = (0 until 60).filter { it !in 18 until 42 }.map { NativeTimedWord("w$it", it * 10_000L, it * 10_000L + 400) }
            var stretches = 0
            val kept = sound.follow(words.joinToString(" ") { it.text }, words) { raw, its, samples ->
                assertTrue(samples.size <= 60 * RATE)
                assertEquals(raw.split(" "), its.map { it.text })
                assertTrue(its.all { it.t0Ms in 0..samples.size * 1000L / RATE && it.t1Ms <= samples.size * 1000L / RATE })
                // Of the second stretch nothing stays.
                if (++stretches == 2) FollowedVoice(raw, its, suppressedAll = true) else FollowedVoice(raw, its)
            }
            assertTrue(stretches >= 6)
            assertTrue(kept.partial)
            assertTrue(kept.words.isNotEmpty() && kept.words.size < words.size)
            assertTrue("the times are those of the recording", words.containsAll(kept.words))
            assertEquals(kept.words.joinToString(" ") { it.text }, kept.text)

            val nothing = sound.follow("all of it", words) { raw, its, _ -> FollowedVoice(raw, its, suppressedAll = true) }
            assertEquals(FollowedVoice("all of it", words, suppressedAll = true), nothing)
        }
    }

    @Test
    fun otherSoundFilesAreReadAsWell() {
        fun file(kind: Int, channels: Int, bits: Int, rate: Int, said: Int, body: ByteBuffer) = tmp.newFile().also {
            val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            header.put("RIFF".toByteArray()).putInt(0).put("WAVEfmt ".toByteArray()).putInt(16)
            header.putShort(kind.toShort()).putShort(channels.toShort()).putInt(rate)
            header.putInt(rate * channels * bits / 8).putShort((channels * bits / 8).toShort()).putShort(bits.toShort())
            header.put("data".toByteArray()).putInt(said)
            it.writeBytes(header.array() + body.array())
        }
        fun bytes(count: Int) = ByteBuffer.allocate(count).order(ByteOrder.LITTLE_ENDIAN)
        val stereo = bytes(8).putShort(16384).putShort(0).putShort(-16384).putShort(-16384)
        // The length it says is that of a stream: there is none.
        WavFile.Reader.open(file(kind = 1, channels = 2, bits = 16, rate = 44_100, said = -1, body = stereo))!!.use {
            assertEquals(44_100, it.sampleRate)
            assertArrayEquals(floatArrayOf(0.25f, -0.5f), it.read(0, it.samples), 0f)
        }
        val floats = bytes(12).putFloat(0.5f).putFloat(-1f).putFloat(0.125f)
        WavFile.Reader.open(file(kind = 3, channels = 1, bits = 32, rate = 16_000, said = 8, body = floats))!!.use {
            assertArrayEquals(floatArrayOf(-1f), it.read(1, it.samples), 0f)
        }
        assertNull(WavFile.Reader.open(file(kind = 1, channels = 1, bits = 24, rate = 48_000, said = 6, body = bytes(6))))
        assertNull(WavFile.Reader.open(tmp.newFile().apply { writeText("ID3 not a WAV file, but a song") }))
        assertNull(WavFile.Reader.open(tmp.newFile()))
    }

    private companion object {
        const val RATE = WavFile.SAMPLE_RATE
        const val SPOKEN = 7 * RATE
        const val ROUND = 8 * RATE
    }
}
