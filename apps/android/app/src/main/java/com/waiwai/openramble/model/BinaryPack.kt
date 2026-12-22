package com.waiwai.openramble.model

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.decodeFromStream
import java.io.FilterInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.time.Instant
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream
import kotlin.math.roundToLong

/**
 * Reads the binary `.ramblepack` that the Mac and iPhone apps write, by the rules of
 * `core/ramble-history/src/orpk.rs`.
 *
 * The layout is `ORPK`, a big-endian version, a compression flag (1 is raw deflate, 0 is none), the
 * SHA-256 of the body, and the body, which is JSON. The words of each take, its flag times and the
 * dictionary come across. Sound, shaped text, snippets and the voice profile stay behind.
 *
 * A pack can hold hours of sound, so it is read as a stream and is never in memory as a whole.
 */
internal object BinaryPack {
    const val HEADER_BYTES = 4 + 4 + 1 + 32
    private const val VERSION = 1

    /** The Swift reader's own limit, so a damaged file cannot fill the memory. */
    private const val MAX_BODY_BYTES = 128L * 1024 * 1024

    private val magic = "ORPK".toByteArray()
    private val json = Json { ignoreUnknownKeys = true }

    @Serializable
    private data class Pack(
        val createdAt: String,
        val sourcePlatform: String,
        val takes: List<PackTake>,
        val dictionaryEntries: List<Term>,
    )

    @Serializable
    private data class PackTake(
        val id: String,
        val createdAt: String,
        val duration: Double = 0.0,
        val text: String,
        val momentFlags: List<Flag>,
    )

    @Serializable
    private data class Flag(
        val id: String,
        val offsetSeconds: Double,
        val label: String? = null,
        val createdAt: String,
    )

    @Serializable
    private data class Term(
        val id: String,
        val spoken: String,
        val written: String,
        val inflects: Boolean,
        val noAcousticBoost: Boolean,
        val allowsPhoneticMatching: Boolean,
    )

    fun starts(header: ByteArray): Boolean = header.take(magic.size) == magic.asList()

    /** Checks the version, and the checksum of [body], which is what follows the [header]. */
    fun verify(header: ByteArray, body: InputStream) {
        if (header.size < HEADER_BYTES) throw ContinuityPackException("The pack ends too early")
        val version = ByteBuffer.wrap(header, 4, 4).int
        if (version != VERSION) throw ContinuityPackException("Unsupported pack version: $version")
        val digest = MessageDigest.getInstance("SHA-256")
        val limited = Limited(body, MAX_BODY_BYTES)
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = limited.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
        if (!digest.digest().contentEquals(header.copyOfRange(9, HEADER_BYTES))) {
            throw ContinuityPackException("Pack SHA-256 mismatch")
        }
    }

    /** Reads a [body] that [verify] has passed. */
    fun read(header: ByteArray, body: InputStream): ContinuityPayload {
        val inflater = Inflater(true)
        try {
            val plain = when (val compression = header[8].toInt()) {
                0 -> body
                1 -> InflaterInputStream(body, inflater, 64 * 1024)
                else -> throw ContinuityPackException("Unknown pack compression: $compression")
            }
            @OptIn(ExperimentalSerializationApi::class)
            return payload(json.decodeFromStream<Pack>(Limited(plain, MAX_BODY_BYTES)))
        } finally {
            inflater.end()
        }
    }

    private fun payload(pack: Pack) = ContinuityPayload(
        exportedAtUnixSecs = unixSecs(pack.createdAt),
        sourceDeviceLabel = pack.sourcePlatform,
        takes = pack.takes.map { take ->
            BundleHistoryEntry(
                id = take.id,
                date = ContinuityPackStore.unixMsToReferenceDate(unixSecs(take.createdAt).coerceAtLeast(0) * 1_000),
                text = take.text,
                durationSec = take.duration.coerceAtLeast(0.0),
            )
        },
        momentFlags = pack.takes.filter { it.momentFlags.isNotEmpty() }.map { take ->
            BundleTakeFlags(
                takeId = take.id,
                flags = take.momentFlags.map { flag ->
                    MomentFlag(
                        id = flag.id,
                        offsetMs = (flag.offsetSeconds.coerceAtLeast(0.0) * 1_000).roundToLong(),
                        label = flag.label,
                        createdAtMs = unixSecs(flag.createdAt) * 1_000,
                    )
                },
            )
        },
        wordbook = pack.dictionaryEntries.map { term ->
            BundleWordBookItem(
                id = term.id,
                spoken = term.spoken,
                written = term.written,
                inflects = term.inflects,
                noAcousticBoost = term.noAcousticBoost,
                allowsPhoneticMatching = term.allowsPhoneticMatching,
            )
        },
    )

    /** `2026-12-21T14:30:05Z`, the one form Swift's `.iso8601` writes. */
    fun unixSecs(date: String): Long {
        val whole = date.length == 20 && date.endsWith("Z")
        return runCatching { Instant.parse(date).epochSecond }.getOrNull()?.takeIf { whole }
            ?: throw ContinuityPackException("A date is not in ISO 8601")
    }

    /** Fails as soon as more than [left] bytes come. */
    private class Limited(input: InputStream, private var left: Long) : FilterInputStream(input) {
        override fun read(): Int = super.read().also { if (it >= 0) spend(1) }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
            super.read(buffer, offset, length).also { if (it > 0) spend(it) }

        private fun spend(count: Int) {
            left -= count
            if (left < 0) throw ContinuityPackException("The pack is too large")
        }
    }
}
