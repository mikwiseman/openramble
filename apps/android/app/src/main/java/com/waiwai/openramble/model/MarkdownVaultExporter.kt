package com.waiwai.openramble.model

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import com.waiwai.openramble.engine.NativeBridge
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.util.Locale
import kotlin.math.round

enum class VaultMode(val key: String, val label: String) {
    ONE_FILE_PER_TAKE("one_file_per_take", "One file per take"),
    DAILY_VOICE_LOG("daily_voice_log", "Daily log (YYYY-MM-DD.md)");

    companion object {
        fun fromKey(raw: String?): VaultMode =
            entries.firstOrNull { it.key == raw } ?: ONE_FILE_PER_TAKE
    }
}

@Serializable
data class VaultTakeMetadata(
    val id: String,
    @SerialName("timestamp_unix_secs")
    val timestampUnixSecs: Long,
    @SerialName("duration_secs")
    val durationSecs: Double,
    val language: String? = null,
    val mode: String = "prose",
    val tags: List<String> = emptyList(),
    val flags: List<MomentFlag> = emptyList(),
    @SerialName("speaker_labels")
    val speakerLabels: List<String> = emptyList(),
    @SerialName("audio_file_name")
    val audioFileName: String? = null,
)

/**
 * Local Markdown & Obsidian vault auto-drop exporter (#11).
 * Mirrors `core/ramble-history/src/markdown_vault.rs` strictly locally (zero network).
 * Skips silently with 0 bytes written whenever Ghost Mode is active.
 */
object MarkdownVaultExporter {
    private val json = Json {
        encodeDefaults = true
        ignoreUnknownKeys = true
    }

    private data class UtcParts(
        val year: Long,
        val month: Int,
        val day: Int,
        val hour: Int,
        val minute: Int,
        val second: Int,
    )

    private fun utcParts(unixSecs: Long): UtcParts {
        val days = Math.floorDiv(unixSecs, 86_400L)
        val secsOfDay = Math.floorMod(unixSecs, 86_400L).toInt()
        val hour = secsOfDay / 3_600
        val minute = (secsOfDay % 3_600) / 60
        val second = secsOfDay % 60

        val z = days + 719_468L
        val era = (if (z >= 0L) z else z - 146_096L) / 146_097L
        val doe = z - era * 146_097L
        val yoe = (doe - doe / 1_460L + doe / 36_524L - doe / 146_096L) / 365L
        val y = yoe + era * 400L
        val doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
        val mp = (5L * doy + 2L) / 153L
        val d = (doy - (153L * mp + 2L) / 5L + 1L).toInt()
        val m = (if (mp < 10L) mp + 3L else mp - 9L).toInt()
        val year = if (m <= 2) y + 1L else y
        return UtcParts(year, m, d, hour, minute, second)
    }

    private fun formatDateIso(unixSecs: Long): String {
        val p = utcParts(unixSecs)
        return String.format(Locale.ROOT, "%04d-%02d-%02d", p.year, p.month, p.day)
    }

    private fun formatTimeHms(unixSecs: Long): String {
        val p = utcParts(unixSecs)
        return String.format(Locale.ROOT, "%02d:%02d:%02d", p.hour, p.minute, p.second)
    }

    private fun formatTimeCompact(unixSecs: Long): String {
        val p = utcParts(unixSecs)
        return String.format(Locale.ROOT, "%02d%02d%02d", p.hour, p.minute, p.second)
    }

    private fun sanitizeId(raw: String): String {
        val sb = StringBuilder(raw.length)
        var lastSep = true
        for (ch in raw) {
            if (ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' || ch == '-' || ch == '_') {
                sb.append(ch)
                lastSep = false
            } else if (!lastSep) {
                sb.append('_')
                lastSep = true
            }
        }
        val trimmed = sb.toString().trim('_')
        return trimmed.ifEmpty { "take" }
    }

    private fun yamlQuote(value: String): String {
        val sb = StringBuilder(value.length + 2)
        sb.append('"')
        for (ch in value) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> sb.append(ch)
            }
        }
        sb.append('"')
        return sb.toString()
    }

    private fun formatDurationValue(secs: Double): String {
        val rounded = if (secs.isFinite() && secs >= 0.0) round(secs * 10.0) / 10.0 else 0.0
        return if (rounded == rounded.toLong().toDouble()) {
            rounded.toLong().toString()
        } else {
            String.format(Locale.ROOT, "%.1f", rounded)
        }
    }

    fun takeFileName(meta: VaultTakeMetadata): String =
        "${formatDateIso(meta.timestampUnixSecs)}_${formatTimeCompact(meta.timestampUnixSecs)}_${sanitizeId(meta.id)}.md"

    fun dailyLogFileName(meta: VaultTakeMetadata): String =
        "${formatDateIso(meta.timestampUnixSecs)}.md"

    fun renderTakeMarkdown(
        meta: VaultTakeMetadata,
        transcript: String,
        useNative: Boolean = true,
    ): String {
        if (useNative) {
            val nativeOut = runCatching {
                NativeBridge.renderMarkdownVaultTake(json.encodeToString(meta), transcript, false)
            }.getOrNull()
            if (nativeOut != null) return nativeOut
        }
        val date = formatDateIso(meta.timestampUnixSecs)
        val time = formatTimeHms(meta.timestampUnixSecs)
        val duration = formatDurationValue(meta.durationSecs)

        return buildString {
            append("---\n")
            append("id: ${yamlQuote(meta.id)}\n")
            append("date: ${yamlQuote(date)}\n")
            append("time: ${yamlQuote(time)}\n")
            append("duration_seconds: $duration\n")
            meta.language?.trim()?.takeIf { it.isNotEmpty() }?.let {
                append("language: ${yamlQuote(it)}\n")
            }
            append("mode: ${yamlQuote(meta.mode)}\n")
            if (meta.tags.isNotEmpty()) {
                append("tags:\n")
                for (tag in meta.tags) append("  - ${yamlQuote(tag)}\n")
            }
            if (meta.speakerLabels.isNotEmpty()) {
                append("speakers:\n")
                for (speaker in meta.speakerLabels) append("  - ${yamlQuote(speaker)}\n")
            }
            meta.audioFileName?.trim()?.takeIf { it.isNotEmpty() }?.let {
                append("audio: ${yamlQuote(it)}\n")
            }
            if (meta.flags.isNotEmpty()) {
                append("moment_flags: ${meta.flags.size}\n")
            }
            append("---\n\n")
            val body = transcript.trim()
            if (body.isNotEmpty()) {
                append(body)
                append('\n')
            }
            if (meta.flags.isNotEmpty()) {
                append("\n## Moment Flags\n\n")
                append(MomentFlags.formatMarkdown(meta.flags))
                append('\n')
            }
            meta.audioFileName?.trim()?.takeIf { it.isNotEmpty() }?.let {
                append("\n![[$it]]\n")
            }
        }
    }

    fun renderDailyLogEntry(
        meta: VaultTakeMetadata,
        transcript: String,
        useNative: Boolean = true,
    ): String {
        if (useNative) {
            val nativeOut = runCatching {
                NativeBridge.renderMarkdownVaultTake(json.encodeToString(meta), transcript, true)
            }.getOrNull()
            if (nativeOut != null) return nativeOut
        }
        val time = formatTimeHms(meta.timestampUnixSecs)
        val duration = formatDurationValue(meta.durationSecs)
        return buildString {
            append("## $time — ${meta.mode} (${duration}s)\n")
            val pills = mutableListOf<String>()
            meta.language?.trim()?.takeIf { it.isNotEmpty() }?.let { pills.add("lang: $it") }
            if (meta.speakerLabels.isNotEmpty()) pills.add("speakers: ${meta.speakerLabels.joinToString(", ")}")
            if (meta.tags.isNotEmpty()) {
                pills.add(meta.tags.joinToString(" ") { "#${it.trim().trimStart('#')}" })
            }
            if (pills.isNotEmpty()) {
                append("_${pills.joinToString(" · ")}_\n\n")
            } else {
                append('\n')
            }
            val body = transcript.trim()
            if (body.isNotEmpty()) {
                append(body)
                append('\n')
            }
            if (meta.flags.isNotEmpty()) {
                append("\n### Moment Flags\n")
                append(MomentFlags.formatMarkdown(meta.flags))
                append('\n')
            }
            meta.audioFileName?.trim()?.takeIf { it.isNotEmpty() }?.let {
                append("\n![[$it]]\n")
            }
        }
    }

    fun dailyLogHeader(unixSecs: Long): String {
        val date = formatDateIso(unixSecs)
        return "---\ndate: ${yamlQuote(date)}\ntype: \"daily-voice-log\"\n---\n\n# Voice Log — $date\n\n"
    }

    /**
     * Writes directly to a local directory. Returns `null` and writes 0 bytes
     * if [ghostModeActive] is true or transcript is blank.
     */
    fun exportToDirectory(
        directory: File,
        meta: VaultTakeMetadata,
        transcript: String,
        mode: VaultMode,
        ghostModeActive: Boolean,
        useNative: Boolean = true,
    ): File? {
        if (ghostModeActive || transcript.isBlank()) return null
        directory.mkdirs()
        return when (mode) {
            VaultMode.ONE_FILE_PER_TAKE -> {
                val out = File(directory, takeFileName(meta))
                out.writeText(renderTakeMarkdown(meta, transcript, useNative = useNative))
                out
            }
            VaultMode.DAILY_VOICE_LOG -> {
                val out = File(directory, dailyLogFileName(meta))
                val entry = renderDailyLogEntry(meta, transcript, useNative = useNative)
                if (!out.exists()) {
                    out.writeText(dailyLogHeader(meta.timestampUnixSecs) + entry)
                } else {
                    out.appendText("\n$entry")
                }
                out
            }
        }
    }

    /**
     * Exports a take into a user-selected Android Storage Access Framework (SAF)
     * document tree (e.g., local Obsidian vault folder). Zero network.
     */
    fun exportToDocumentTree(
        context: Context,
        treeUri: Uri,
        meta: VaultTakeMetadata,
        transcript: String,
        mode: VaultMode,
        ghostModeActive: Boolean,
    ): Boolean {
        if (ghostModeActive || transcript.isBlank()) return false
        return runCatching {
            val resolver = context.contentResolver
            val treeDocId = DocumentsContract.getTreeDocumentId(treeUri)
            val parentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocId)
            val fileName = when (mode) {
                VaultMode.ONE_FILE_PER_TAKE -> takeFileName(meta)
                VaultMode.DAILY_VOICE_LOG -> dailyLogFileName(meta)
            }
            val existingUri = findChildDocument(context, treeUri, treeDocId, fileName)
            when (mode) {
                VaultMode.ONE_FILE_PER_TAKE -> {
                    val targetUri = existingUri ?: DocumentsContract.createDocument(
                        resolver,
                        parentDocUri,
                        "text/markdown",
                        fileName,
                    ) ?: return@runCatching false
                    val md = renderTakeMarkdown(meta, transcript)
                    resolver.openOutputStream(targetUri, "wt")?.use { out ->
                        out.write(md.toByteArray(Charsets.UTF_8))
                    } ?: return@runCatching false
                    true
                }
                VaultMode.DAILY_VOICE_LOG -> {
                    val entry = renderDailyLogEntry(meta, transcript)
                    if (existingUri != null) {
                        val current = resolver.openInputStream(existingUri)?.bufferedReader()?.use { it.readText() }.orEmpty()
                        val combined = if (current.isBlank()) {
                            dailyLogHeader(meta.timestampUnixSecs) + entry
                        } else {
                            "$current\n$entry"
                        }
                        resolver.openOutputStream(existingUri, "wt")?.use { out ->
                            out.write(combined.toByteArray(Charsets.UTF_8))
                        } ?: return@runCatching false
                    } else {
                        val created = DocumentsContract.createDocument(
                            resolver,
                            parentDocUri,
                            "text/markdown",
                            fileName,
                        ) ?: return@runCatching false
                        val full = dailyLogHeader(meta.timestampUnixSecs) + entry
                        resolver.openOutputStream(created, "wt")?.use { out ->
                            out.write(full.toByteArray(Charsets.UTF_8))
                        } ?: return@runCatching false
                    }
                    true
                }
            }
        }.getOrDefault(false)
    }

    private fun findChildDocument(
        context: Context,
        treeUri: Uri,
        parentDocId: String,
        targetDisplayName: String,
    ): Uri? {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        )
        context.contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            val idCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            while (cursor.moveToNext()) {
                val name = if (nameCol >= 0) cursor.getString(nameCol) else null
                if (name == targetDisplayName && idCol >= 0) {
                    val docId = cursor.getString(idCol)
                    return DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                }
            }
        }
        return null
    }
}
