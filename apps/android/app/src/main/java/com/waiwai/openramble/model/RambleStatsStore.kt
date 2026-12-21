package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

@Serializable
data class DailyActivity(
    /** Calendar date encoded as YYYYMMDD (e.g. 20261221). */
    val day: Int,
    val words: Long,
    val takes: Int,
)

/**
 * Strictly numeric local dictation statistics (#20).
 * Privacy invariant: 0 dictated words, transcripts, or file names are ever stored.
 * Wire-compatible with `core/ramble-history/src/stats.rs`.
 */
@Serializable
data class RambleStats(
    @SerialName("total_words")
    val totalWords: Long = 0L,
    @SerialName("total_speaking_seconds")
    val totalSpeakingSeconds: Double = 0.0,
    @SerialName("total_takes")
    val totalTakes: Long = 0L,
    @SerialName("longest_unbroken_seconds")
    val longestUnbrokenSeconds: Double = 0.0,
    @SerialName("longest_unbroken_words")
    val longestUnbrokenWords: Long = 0L,
    @SerialName("noisy_rescues")
    val noisyRescues: Long = 0L,
    @SerialName("voice_lock_rescues")
    val voiceLockRescues: Long = 0L,
    @SerialName("current_streak_days")
    val currentStreakDays: Int = 0,
    @SerialName("longest_streak_days")
    val longestStreakDays: Int = 0,
    @SerialName("daily_activity")
    val dailyActivity: List<DailyActivity> = emptyList(),
) {
    fun averageWpm(): Double {
        if (totalSpeakingSeconds <= 0.0 || totalWords == 0L) return 0.0
        return totalWords.toDouble() / (totalSpeakingSeconds / 60.0)
    }

    fun speedMultiplierVsTyping(): Double = averageWpm() / TYPING_BASELINE_WPM

    fun minutesReclaimed(): Double {
        if (totalWords == 0L) return 0.0
        val typingMinutes = totalWords.toDouble() / TYPING_BASELINE_WPM
        val speakingMinutes = totalSpeakingSeconds / 60.0
        return (typingMinutes - speakingMinutes).coerceAtLeast(0.0)
    }

    fun hoursReclaimed(): Double = minutesReclaimed() / 60.0

    fun totalRescues(): Long = noisyRescues + voiceLockRescues

    fun renderBauspielSvg(width: Int = 640, height: Int = 400, useNative: Boolean = true): String {
        if (useNative) {
            val nativeSvg = runCatching {
                NativeBridge.renderBauspielStatsSvg(jsonCodec.encodeToString(this), width, height)
            }.getOrNull()
            if (nativeSvg != null) return nativeSvg
        }
        return renderBauspielSvgKotlin(width, height)
    }

    private fun renderBauspielSvgKotlin(width: Int, height: Int): String {
        val w = width.coerceAtLeast(320)
        val h = height.coerceAtLeast(200)
        val wpm = averageWpm().roundToLong()
        val speedX = speedMultiplierVsTyping()
        val reclaimedMin = minutesReclaimed()
        val reclaimedLabel = if (reclaimedMin >= 60.0) {
            String.format(Locale.ROOT, "%.1fh", hoursReclaimed())
        } else {
            String.format(Locale.ROOT, "%.0fm", reclaimedMin.roundToLong().toDouble())
        }
        val longestS = longestUnbrokenSeconds.roundToLong()
        val rescues = totalRescues()

        val pad = 28
        val sculptureLeft = pad
        val sculptureWidth = ((w - pad * 2) * 58) / 100
        val sculptureBottom = (h - pad - 54).coerceAtLeast(pad + 60)
        val sculptureMaxH = (sculptureBottom - pad - 42).coerceAtLeast(60)

        val recent = if (dailyActivity.isEmpty()) {
            listOf(max(1L, totalWords))
        } else {
            dailyActivity.takeLast(12).map { it.words }
        }
        val maxWords = max(1L, recent.maxOrNull() ?: 1L)
        val palette = arrayOf("#E03C28", "#1F56B8", "#F0B429", "#141414")

        val cols = max(1, recent.size)
        val gap = 6
        val colW = max(10, (sculptureWidth - gap * (cols - 1)) / cols)

        return buildString(2048) {
            append("""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" width="$w" height="$h" role="img" aria-label="OpenRamble Bauspiel stats card">""")
            append("""<rect x="0" y="0" width="$w" height="$h" rx="16" fill="#F7F4EC"/>""")
            append("""<rect x="10" y="10" width="${w - 20}" height="${h - 20}" rx="10" fill="none" stroke="#141414" stroke-width="2"/>""")
            append("""<text x="$pad" y="${pad + 18}" font-family="ui-sans-serif, system-ui, sans-serif" font-size="13" font-weight="700" letter-spacing="2" fill="#141414">OPENRAMBLE // BAUSPIEL</text>""")
            append("""<rect x="$sculptureLeft" y="$sculptureBottom" width="$sculptureWidth" height="6" fill="#141414"/>""")

            recent.forEachIndexed { i, words ->
                val ratio = (words.toDouble() / maxWords.toDouble()).coerceIn(0.14, 1.0)
                val blockH = max(16, (sculptureMaxH * ratio).roundToInt())
                val x = sculptureLeft + i * (colW + gap)
                val y = (sculptureBottom - blockH).coerceAtLeast(0)
                val color = palette[(i + (words % palette.size).toInt()) % palette.size]
                append("""<rect x="$x" y="$y" width="$colW" height="$blockH" fill="$color"/>""")
                val crownR = (colW / 2).coerceIn(4, 12)
                when ((i + (words % 3L).toInt()) % 3) {
                    0 -> if (y > pad + 32) {
                        val cx = x + colW / 2
                        val cy = (y - crownR - 3).coerceAtLeast(0)
                        append("""<circle cx="$cx" cy="$cy" r="$crownR" fill="${palette[(i + 2) % 3]}"/>""")
                    }
                    1 -> if (y > pad + 30) {
                        val capY = (y - 11).coerceAtLeast(0)
                        append("""<rect x="$x" y="$capY" width="$colW" height="8" fill="#141414"/>""")
                    }
                    else -> {
                        val archY = y + 4
                        val cx = x + colW / 2
                        val endX = cx + min(crownR, colW / 2)
                        append("""<path d="M $x $archY A $crownR $crownR 0 0 1 $endX $archY Z" fill="#F7F4EC" opacity="0.35"/>""")
                    }
                }
            }

            val panelX = sculptureLeft + sculptureWidth + 24
            val rows = listOf(
                Triple("WORDS", "$totalWords", "#E03C28"),
                Triple("AVG WPM", String.format(Locale.ROOT, "%d (%.1fx)", wpm, speedX), "#1F56B8"),
                Triple("RECLAIMED", reclaimedLabel, "#F0B429"),
                Triple("STREAK", "${currentStreakDays}d / ${longestStreakDays}d max", "#141414"),
                Triple("RESCUES", "$rescues (${longestS}s max)", "#1F56B8"),
            )
            rows.forEachIndexed { idx, (label, value, dot) ->
                val rowY = pad + 44 + idx * 52
                if (rowY + 18 < h - 18) {
                    append("""<rect x="$panelX" y="${rowY - 14}" width="8" height="26" fill="$dot"/>""")
                    append("""<text x="${panelX + 16}" y="${rowY - 3}" font-family="ui-sans-serif, system-ui, sans-serif" font-size="10" font-weight="700" letter-spacing="1.5" fill="#555555">$label</text>""")
                    append("""<text x="${panelX + 16}" y="${rowY + 16}" font-family="ui-monospace, monospace" font-size="18" font-weight="700" fill="#141414">$value</text>""")
                }
            }
            append("""<text x="$pad" y="${h - 24}" font-family="ui-monospace, monospace" font-size="11" fill="#555555">100% LOCAL · 0 WORDS STORED · VS 53 WPM TYPING · $totalTakes TAKES</text>""")
            append("</svg>")
        }
    }

    companion object {
        const val TYPING_BASELINE_WPM: Double = 53.0
        internal val jsonCodec = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
            prettyPrint = true
        }
    }
}

class RambleStatsStore(
    private val file: File,
) {
    private val _stats = MutableStateFlow(load())
    val stats: StateFlow<RambleStats> = _stats.asStateFlow()

    @Synchronized
    fun recordTake(
        wordCount: Long,
        speakingSeconds: Double,
        dayYyyymmdd: Int = todayYyyymmdd(),
        noisyRescue: Boolean = false,
        voiceLockRescue: Boolean = false,
        ghostModeActive: Boolean = false,
    ) {
        if (ghostModeActive) return
        val cleanSecs = if (speakingSeconds.isFinite() && speakingSeconds > 0.0) speakingSeconds else 0.0
        val cleanWords = wordCount.coerceAtLeast(0L)
        val cur = _stats.value

        val updatedDaily = cur.dailyActivity.toMutableList()
        val existingIdx = updatedDaily.indexOfFirst { it.day == dayYyyymmdd }
        if (existingIdx >= 0) {
            val e = updatedDaily[existingIdx]
            updatedDaily[existingIdx] = e.copy(words = e.words + cleanWords, takes = e.takes + 1)
        } else {
            updatedDaily.add(DailyActivity(day = dayYyyymmdd, words = cleanWords, takes = 1))
            updatedDaily.sortBy { it.day }
        }
        val (currentStreak, longestStreak) = computeStreaks(updatedDaily)
        val next = cur.copy(
            totalWords = cur.totalWords + cleanWords,
            totalSpeakingSeconds = cur.totalSpeakingSeconds + cleanSecs,
            totalTakes = cur.totalTakes + 1L,
            longestUnbrokenSeconds = max(cur.longestUnbrokenSeconds, cleanSecs),
            longestUnbrokenWords = max(cur.longestUnbrokenWords, cleanWords),
            noisyRescues = cur.noisyRescues + if (noisyRescue) 1L else 0L,
            voiceLockRescues = cur.voiceLockRescues + if (voiceLockRescue) 1L else 0L,
            currentStreakDays = currentStreak,
            longestStreakDays = longestStreak,
            dailyActivity = updatedDaily,
        )
        commit(next)
    }

    @Synchronized
    fun reset() {
        commit(RambleStats())
    }

    private fun load(): RambleStats {
        if (!file.exists()) return RambleStats()
        return runCatching {
            RambleStats.jsonCodec.decodeFromString<RambleStats>(file.readText())
        }.getOrDefault(RambleStats())
    }

    private fun commit(next: RambleStats) {
        _stats.value = next
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(RambleStats.jsonCodec.encodeToString(next))
        if (!tmp.renameTo(file)) {
            file.writeText(tmp.readText())
            tmp.delete()
        }
    }

    companion object {
        fun todayYyyymmdd(nowMs: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()): Int {
            val d = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
            return d.year * 10_000 + d.monthValue * 100 + d.dayOfMonth
        }

        fun countWords(text: String): Long =
            text.trim().split(Regex("\\s+")).count { it.isNotEmpty() }.toLong()

        private fun yyyymmddToSerialDay(day: Int): Long? {
            val year = (day / 10_000).toLong()
            val month = ((day / 100) % 100).toLong()
            val dom = (day % 100).toLong()
            if (month !in 1L..12L || dom !in 1L..31L || year < 1970L) return null
            val y = if (month <= 2L) year - 1L else year
            val era = (if (y >= 0L) y else y - 399L) / 400L
            val yoe = y - era * 400L
            val doy = (153L * (if (month > 2L) month - 3L else month + 9L) + 2L) / 5L + dom - 1L
            val doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
            return era * 146_097L + doe - 719_468L
        }

        internal fun computeStreaks(activity: List<DailyActivity>): Pair<Int, Int> {
            val serials = activity.mapNotNull { yyyymmddToSerialDay(it.day) }.sorted().distinct()
            if (serials.isEmpty()) return 0 to 0
            var longest = 1
            var run = 1
            for (i in 1 until serials.size) {
                if (serials[i] == serials[i - 1] + 1L) {
                    run++
                } else {
                    run = 1
                }
                if (run > longest) longest = run
            }
            return run to longest
        }
    }
}
