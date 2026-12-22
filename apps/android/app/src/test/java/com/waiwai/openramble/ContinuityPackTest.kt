package com.waiwai.openramble

import com.waiwai.openramble.model.BinaryPack
import com.waiwai.openramble.model.BundleHistoryEntry
import com.waiwai.openramble.model.BundleWordBookItem
import com.waiwai.openramble.model.ContinuityPackException
import com.waiwai.openramble.model.ContinuityPackStore
import com.waiwai.openramble.model.ContinuityPayload
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.SettingsState
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TakeStore
import com.waiwai.openramble.model.WordBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream

class ContinuityPackTest {
    @get:Rule
    val tmp = TemporaryFolder()

    /**
     * Written by the Swift apps' own `ContinuityBundle.write`, from made-up content. It is a copy of
     * `core/ramble-history/tests/fixtures/from-swift.ramblepack`, a recording: never edit it.
     */
    private val fromSwift = javaClass.getResourceAsStream("/from-swift.ramblepack")!!.use { it.readBytes() }

    private val day = 86_400_000L
    private val now = System.currentTimeMillis()

    private fun read(bytes: ByteArray): ContinuityPayload = ContinuityPackStore.read { bytes.inputStream() }

    private fun words() = WordBook(File(tmp.newFolder(), "words.json"))

    private fun own(vararg daysAgo: Long) = TakeStore(tmp.newFolder()).apply {
        for (days in daysAgo) {
            add(Take(id = "own-$days", createdAtMs = now - days * day, text = "own $days", state = TakeState.WRITTEN))
        }
    }

    private fun phone(vararg daysAgo: Long) = ContinuityPayload(
        exportedAtUnixSecs = 0,
        takes = daysAgo.map {
            BundleHistoryEntry("phone-$it", ContinuityPackStore.unixMsToReferenceDate(now - it * day), "phone $it")
        },
        wordbook = listOf(BundleWordBookItem("w", "сентри", "Sentry")),
    )

    private fun pack(body: ByteArray, compression: Int): ByteArray =
        "ORPK".toByteArray() + byteArrayOf(0, 0, 0, 1, compression.toByte()) +
            MessageDigest.getInstance("SHA-256").digest(body) + body

    // ---- Reading what the Mac and the iPhone write ------------------------------

    @Test
    fun aPackTheSwiftAppsWroteComesAcross() {
        val pack = read(fromSwift)
        assertEquals("iOS", pack.sourceDeviceLabel)
        assertEquals(1_797_867_005L, pack.exportedAtUnixSecs)
        assertNull(pack.voiceLock)

        val store = own()
        val book = words()
        val merged = ContinuityPackStore.mergeInto(pack, store, book)
        assertEquals(2 to 1, merged.addedTakes to merged.addedWords)

        val (first, second) = store.takes.value
        assertEquals("Bring the printed contract on Wednesday.", first.text)
        assertEquals(1_797_863_405_000L, first.createdAtMs)
        assertEquals(12.5, first.durationSec, 0.0)
        assertNull("the sound stays behind, so no row may say it is there", first.audioFileName)
        assertEquals(listOf(4_200L, 9_000L), first.flags.map { it.offsetMs })
        assertEquals(listOf("Contract", null), first.flags.map { it.label })
        assertEquals("Поезд уходит в шесть.\nВстретимся у «третьего» вагона 🚆", second.text)
        assertEquals("29 February", 1_709_208_000_000L, second.createdAtMs)

        val word = book.entries.value.single()
        assertEquals("сентри" to "Sentry", word.spoken to word.written)
        assertTrue(!word.inflects && word.noAcousticBoost && !word.allowsPhoneticMatching)

        assertEquals("a second import adds nothing", 0, ContinuityPackStore.mergeInto(pack, store, book).addedTakes)
    }

    @Test
    fun aPackIsAlsoReadWithoutCompression() {
        val body = """{"createdAt":"2026-12-21T15:30:05Z","sourcePlatform":"macOS","takes":[],"dictionaryEntries":[]}"""
        assertEquals("macOS", read(pack(body.toByteArray(), compression = 0)).sourceDeviceLabel)
        assertThrows(ContinuityPackException::class.java) { read(pack(body.toByteArray(), compression = 7)) }
    }

    @Test
    fun aDamagedOrNewerPackIsRefused() {
        fun refusal(bytes: ByteArray) =
            assertThrows(ContinuityPackException::class.java) { read(bytes) }.message.orEmpty()

        assertTrue(refusal(fromSwift.copyOf(40)).contains("too early"))
        assertTrue(refusal(fromSwift.copyOf(fromSwift.size - 1)).contains("SHA-256"))
        val flipped = fromSwift.copyOf().also { it[it.lastIndex] = (it.last().toInt() xor 1).toByte() }
        assertTrue(refusal(flipped).contains("SHA-256"))
        assertTrue(refusal(fromSwift.copyOf().also { it[7] = 2 }).contains("version: 2"))
        assertThrows(IllegalArgumentException::class.java) { read("not a pack".toByteArray()) }
    }

    @Test
    fun aHugeFileIsRefusedWithoutFillingTheMemory() {
        // 129 MB of blanks, which pack into a small file.
        val packed = ByteArrayOutputStream()
        DeflaterOutputStream(packed, Deflater(Deflater.BEST_SPEED, true)).use { out ->
            val blanks = ByteArray(1024 * 1024) { ' '.code.toByte() }
            repeat(129) { out.write(blanks) }
        }
        val bomb = assertThrows(ContinuityPackException::class.java) { read(pack(packed.toByteArray(), 1)) }
        assertTrue(bomb.message.orEmpty().contains("too large"))

        // Files that never end, in either form.
        for (start in listOf(fromSwift.copyOf(BinaryPack.HEADER_BYTES), "{".toByteArray())) {
            var served = 0L
            val endless = object : InputStream() {
                override fun read(): Int = if (served < start.size) start[served++.toInt()].toInt() and 0xFF else 0x20
                override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                    if (served < start.size) return super.read(buffer, offset, 1)
                    buffer.fill(0x20, offset, offset + length)
                    served += length
                    return length
                }
            }
            val refused = assertThrows(ContinuityPackException::class.java) { ContinuityPackStore.read { endless } }
            assertTrue(refused.message.orEmpty().contains("too large"))
        }
    }

    @Test
    fun datesAreReadStrictly() {
        assertEquals(0L, BinaryPack.unixSecs("1970-01-01T00:00:00Z"))
        assertEquals(951_868_800L, BinaryPack.unixSecs("2000-03-01T00:00:00Z"))
        for (wrong in listOf("", "2026-12-21", "2026-12-21T14:30:05+01:00", "2026-13-21T14:30:05Z", "2026-12-21T14:30:5.0Z")) {
            assertThrows(wrong, ContinuityPackException::class.java) { BinaryPack.unixSecs(wrong) }
        }
    }

    // ---- An import only adds ----------------------------------------------------

    @Test
    fun aPackNeverPushesOutThePersonsOwnTakes() {
        val store = own(0, 2)
        val limit = SettingsState(maxTakesLimit = 3)
        val merged = ContinuityPackStore.mergeInto(phone(30, 1, 3), store, words(), limit)
        assertEquals("one place was free", 1, merged.addedTakes)
        assertEquals(listOf("own 0", "phone 1", "own 2"), store.takes.value.map { it.text })
        assertEquals(0, ContinuityPackStore.mergeInto(phone(0, 3), store, words(), limit).addedTakes)

        store.enforceLimit(3)
        assertEquals("nothing goes at the next dictation", 3, store.takes.value.size)
    }

    @Test
    fun whatHistoryMayNotKeepDoesNotComeIn() {
        val store = own(2)
        val week = SettingsState(keepDictations = KeepDictations.DAYS_7)
        assertEquals(1, ContinuityPackStore.mergeInto(phone(30, 1), store, words(), week).addedTakes)
        assertEquals(listOf("phone 1", "own 2"), store.takes.value.map { it.text })

        for (off in listOf(SettingsState(keepDictations = KeepDictations.NEVER), SettingsState(ghostMode = true))) {
            val merged = ContinuityPackStore.mergeInto(phone(0, 3), store, words(), off)
            assertEquals("the words still come", 0 to 1, merged.addedTakes to merged.addedWords)
        }
        assertEquals(2, store.takes.value.size)
    }

    @Test
    fun aTakeThatIsHereAlreadyStaysAsItIs() {
        val store = TakeStore(tmp.newFolder())
        val mine = Take(id = "abc-1", createdAtMs = now, text = "Mine, corrected", audioFileName = "abc-1.wav", state = TakeState.WRITTEN)
        store.add(mine)
        val date = ContinuityPackStore.unixMsToReferenceDate(now - now % 1_000)
        val back = ContinuityPayload(
            exportedAtUnixSecs = 0,
            takes = listOf(
                BundleHistoryEntry("ABC-1", date, "Mine, as it was heard"),
                BundleHistoryEntry("other-id", date, "Mine, corrected"),
                BundleHistoryEntry("blank", date, " \n"),
            ),
        )
        assertEquals(0, ContinuityPackStore.mergeInto(back, store, words()).addedTakes)
        assertEquals(listOf(mine), store.takes.value)
        assertFalse(store.takes.value.any { it.text.isBlank() })
    }
}
