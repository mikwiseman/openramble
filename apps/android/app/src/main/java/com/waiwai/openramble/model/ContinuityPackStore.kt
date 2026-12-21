package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.security.MessageDigest
import java.util.zip.CRC32

@Serializable
data class BundleHistoryEntry(
    val id: String,
    /** Seconds since 2001-01-01 00:00:00 UTC (matches core/ramble-history ReferenceDate). */
    val date: Double,
    val text: String,
    val audioFileName: String? = null,
    val voiceLockSuppressed: Boolean = false,
)

@Serializable
data class BundleTakeFlags(
    @SerialName("take_id")
    val takeId: String,
    val flags: List<MomentFlag> = emptyList(),
)

@Serializable
data class BundleWordBookItem(
    val id: String,
    val spoken: String,
    val written: String,
    val inflects: Boolean = true,
    @SerialName("no_acoustic_boost")
    val noAcousticBoost: Boolean = false,
    @SerialName("allows_phonetic_matching")
    val allowsPhoneticMatching: Boolean = true,
)

@Serializable
data class BundleVoiceLockMetadata(
    @SerialName("profile_id")
    val profileId: String,
    @SerialName("enrolled_at_unix_secs")
    val enrolledAtUnixSecs: Long,
    @SerialName("embedding_dim")
    val embeddingDim: Int,
    @SerialName("embedding_sha256")
    val embeddingSha256: String,
    val threshold: Float,
    val enabled: Boolean,
)

@Serializable
data class ContinuityPayload(
    @SerialName("exported_at_unix_secs")
    val exportedAtUnixSecs: Long,
    @SerialName("source_device_label")
    val sourceDeviceLabel: String? = null,
    val takes: List<BundleHistoryEntry> = emptyList(),
    @SerialName("moment_flags")
    val momentFlags: List<BundleTakeFlags> = emptyList(),
    val wordbook: List<BundleWordBookItem> = emptyList(),
    @SerialName("voice_lock")
    val voiceLock: BundleVoiceLockMetadata? = null,
)

@Serializable
data class ContinuityBundle(
    val format: String,
    @SerialName("schema_version")
    val schemaVersion: Int,
    @SerialName("payload_crc32")
    val payloadCrc32: Long,
    @SerialName("payload_sha256")
    val payloadSha256: String,
    val payload: ContinuityPayload,
)

data class ContinuityMergeResult(
    val addedTakes: Int,
    val addedWords: Int,
)

class ContinuityPackException(message: String) : IllegalArgumentException(message)

/**
 * Zero-Cloud Continuity Pack (`.ramblepack`) exporter, verifier, and merger (#10).
 *
 * Wire-compatible with `core/ramble-history/src/continuity.rs` (`openramble.ramblepack.v1`,
 * IEEE 802.3 CRC-32 + SHA-256 integrity checks, strictly local SAF/Share transfer).
 */
object ContinuityPackStore {
    const val FORMAT = "openramble.ramblepack.v1"
    const val SCHEMA_VERSION = 1
    const val EXTENSION = "ramblepack"
    private const val REFERENCE_DATE_OFFSET_SECS = 978_307_200.0

    private val canonicalJson = Json {
        prettyPrint = false
        encodeDefaults = false
        explicitNulls = false
        ignoreUnknownKeys = true
    }

    private val prettyJson = Json {
        prettyPrint = true
        encodeDefaults = true
        explicitNulls = false
        ignoreUnknownKeys = true
    }

    fun crc32Ieee(bytes: ByteArray): Long {
        val crc = CRC32()
        crc.update(bytes)
        return crc.value and 0xFFFFFFFFL
    }

    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val sb = StringBuilder(digest.size * 2)
        for (b in digest) {
            sb.append(String.format("%02x", b.toInt() and 0xFF))
        }
        return sb.toString()
    }

    fun unixMsToReferenceDate(unixMs: Long): Double = (unixMs / 1000.0) - REFERENCE_DATE_OFFSET_SECS

    fun referenceDateToUnixMs(refSecs: Double): Long = ((refSecs + REFERENCE_DATE_OFFSET_SECS) * 1000.0).toLong()

    fun exportPack(
        takes: List<Take>,
        wordBook: WordBook,
        sourceDeviceLabel: String? = "Android",
        exportedAtUnixSecs: Long = System.currentTimeMillis() / 1000L,
        useNative: Boolean = true,
    ): String {
        val writtenTakes = takes.filter { it.state == TakeState.WRITTEN && it.text.isNotBlank() }
        val entries = writtenTakes.map { take ->
            BundleHistoryEntry(
                id = take.id,
                date = unixMsToReferenceDate(take.createdAtMs),
                text = take.cleanVerbatimText(),
                audioFileName = take.audioFileName,
                voiceLockSuppressed = take.voiceLockSuppressed,
            )
        }
        val flags = writtenTakes.filter { it.flags.isNotEmpty() }.map { take ->
            BundleTakeFlags(takeId = take.id, flags = take.flags)
        }
        val words = wordBook.entries.value.map { r ->
            BundleWordBookItem(
                id = r.id,
                spoken = r.spoken,
                written = r.written,
                inflects = r.inflects,
                noAcousticBoost = r.noAcousticBoost,
                allowsPhoneticMatching = r.allowsPhoneticMatching,
            )
        }
        val payload = ContinuityPayload(
            exportedAtUnixSecs = exportedAtUnixSecs,
            sourceDeviceLabel = sourceDeviceLabel,
            takes = entries,
            momentFlags = flags,
            wordbook = words,
            voiceLock = null,
        )
        return sealPayload(payload, useNative = useNative)
    }

    fun sealPayload(payload: ContinuityPayload, useNative: Boolean = true): String {
        val payloadJson = canonicalJson.encodeToString(payload)
        if (useNative) {
            val nativeSealed = runCatching {
                NativeBridge.sealContinuityPackJson(payloadJson)
            }.getOrNull()
            if (nativeSealed != null) return nativeSealed
        }
        val bytes = payloadJson.toByteArray(Charsets.UTF_8)
        val bundle = ContinuityBundle(
            format = FORMAT,
            schemaVersion = SCHEMA_VERSION,
            payloadCrc32 = crc32Ieee(bytes),
            payloadSha256 = sha256Hex(bytes),
            payload = payload,
        )
        return prettyJson.encodeToString(bundle)
    }

    fun verifyAndParse(bundleJson: String, useNative: Boolean = true): ContinuityBundle {
        if (useNative) {
            // Try native verifier first when JNI library is available on Android.
            val nativeAttempt = runCatching {
                NativeBridge.verifyContinuityPackJson(bundleJson)
            }
            if (nativeAttempt.isSuccess) {
                return prettyJson.decodeFromString(nativeAttempt.getOrThrow())
            }
            val err = nativeAttempt.exceptionOrNull()
            // If native library IS loaded and rejected the bundle (RuntimeException, not UnsatisfiedLinkError), rethrow!
            if (err != null && err !is UnsatisfiedLinkError && err !is NoClassDefFoundError) {
                throw ContinuityPackException(err.message ?: "Continuity pack verification failed")
            }
        }

        val bundle = try {
            prettyJson.decodeFromString<ContinuityBundle>(bundleJson)
        } catch (e: Exception) {
            throw ContinuityPackException("Invalid .ramblepack JSON: ${e.message}")
        }
        if (bundle.format != FORMAT) {
            throw ContinuityPackException("Unsupported continuity pack format: ${bundle.format}")
        }
        if (bundle.schemaVersion != SCHEMA_VERSION) {
            throw ContinuityPackException("Unsupported continuity schema version: ${bundle.schemaVersion}")
        }
        val bytes = canonicalJson.encodeToString(bundle.payload).toByteArray(Charsets.UTF_8)
        val actualCrc = crc32Ieee(bytes)
        if (actualCrc != (bundle.payloadCrc32 and 0xFFFFFFFFL)) {
            throw ContinuityPackException("Bundle CRC-32 mismatch")
        }
        val actualSha = sha256Hex(bytes)
        if (!actualSha.equals(bundle.payloadSha256, ignoreCase = true)) {
            throw ContinuityPackException("Bundle SHA-256 mismatch")
        }
        return bundle
    }

    fun mergeInto(
        bundle: ContinuityBundle,
        takeStore: TakeStore,
        wordBook: WordBook,
    ): ContinuityMergeResult {
        val flagMap = bundle.payload.momentFlags.associate { it.takeId to it.flags }
        val existingIds = takeStore.takes.value.mapTo(HashSet()) { it.id }
        var addedTakes = 0
        for (entry in bundle.payload.takes) {
            if (entry.id in existingIds) continue
            existingIds.add(entry.id)
            takeStore.add(
                Take(
                    id = entry.id,
                    createdAtMs = referenceDateToUnixMs(entry.date),
                    durationSec = 0.0,
                    audioFileName = null,
                    text = entry.text,
                    rawVerbatimText = entry.text,
                    flags = flagMap[entry.id].orEmpty(),
                    state = TakeState.WRITTEN,
                    voiceLockSuppressed = entry.voiceLockSuppressed,
                ),
            )
            addedTakes++
        }

        var addedWords = 0
        if (bundle.payload.wordbook.isNotEmpty()) {
            val imported = DictionaryBundle(
                replacements = bundle.payload.wordbook.map { w ->
                    DictionaryReplacement(
                        id = w.id,
                        spoken = w.spoken,
                        written = w.written,
                        inflects = w.inflects,
                        noAcousticBoost = w.noAcousticBoost,
                        allowsPhoneticMatching = w.allowsPhoneticMatching,
                    )
                },
            )
            val result = wordBook.mergeJson(DictionaryTransfer.export(imported.replacements))
            addedWords = result.added + result.updated
        }
        return ContinuityMergeResult(addedTakes = addedTakes, addedWords = addedWords)
    }
}
