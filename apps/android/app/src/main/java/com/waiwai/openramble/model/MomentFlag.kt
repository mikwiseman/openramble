package com.waiwai.openramble.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.Locale
import kotlin.math.abs

/**
 * Timestamped moment bookmark dropped during a ramble or pocket walk.
 * Mirrors `core/ramble-history/src/flags.rs`.
 */
@Serializable
data class MomentFlag(
    val id: String,
    @SerialName("offset_ms")
    val offsetMs: Long,
    val label: String? = null,
    @SerialName("created_at_ms")
    val createdAtMs: Long = 0L,
) {
    val cleanLabel: String?
        get() = label?.trim()?.takeIf { it.isNotEmpty() }

    fun timestampLabel(): String = MomentFlags.formatOffsetMs(offsetMs)

    fun toMarkdownBullet(): String {
        val text = cleanLabel ?: "Flagged moment"
        return "- [${timestampLabel()}] $text"
    }
}

object MomentFlags {
    fun formatOffsetMs(offsetMs: Long): String {
        val safe = offsetMs.coerceAtLeast(0L)
        val totalSecs = safe / 1_000L
        val hours = totalSecs / 3_600L
        val mins = (totalSecs % 3_600L) / 60L
        val secs = totalSecs % 60L
        return if (hours > 0L) {
            String.format(Locale.ROOT, "%02d:%02d:%02d", hours, mins, secs)
        } else {
            String.format(Locale.ROOT, "%02d:%02d", mins, secs)
        }
    }

    fun sorted(flags: List<MomentFlag>): List<MomentFlag> =
        flags.sortedWith(compareBy<MomentFlag> { it.offsetMs }.thenBy { it.createdAtMs }.thenBy { it.id })

    fun formatMarkdown(flags: List<MomentFlag>): String =
        sorted(flags).joinToString("\n") { it.toMarkdownBullet() }

    fun filterTimeline(flags: List<MomentFlag>, startMs: Long, endMs: Long): List<MomentFlag> {
        val lo = minOf(startMs, endMs)
        val hi = maxOf(startMs, endMs)
        return sorted(flags).filter { it.offsetMs in lo..hi }
    }

    fun nearest(flags: List<MomentFlag>, offsetMs: Long, toleranceMs: Long): MomentFlag? =
        flags
            .mapNotNull { flag ->
                val dist = abs(flag.offsetMs - offsetMs)
                if (dist <= toleranceMs) dist to flag else null
            }
            .minWithOrNull(compareBy<Pair<Long, MomentFlag>> { it.first }.thenBy { it.second.offsetMs })
            ?.second
}
