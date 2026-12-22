package com.waiwai.openramble.ui.components

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.waiwai.openramble.R
import com.waiwai.openramble.model.RambleStats
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.textStyle
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.roundToLong

private val PaperBg = Color(0xFFF7F4EC)
private val BauhausInk = Color(0xFF141414)
private val BauhausVermilion = Color(0xFFE03C28)
private val BauhausCobalt = Color(0xFF1F56B8)
private val BauhausOchre = Color(0xFFF0B429)
private val BauhausMuted = Color(0xFF555555)

/**
 * Expressive Bauspiel geometric sculpture card for strictly numeric local stats (#20).
 * Zero dictated words ever enter this card; supports 1-tap Share PNG via FileProvider.
 */
@Composable
fun BauspielStatsCard(
    stats: RambleStats,
    modifier: Modifier = Modifier,
    onShared: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val metrics = statMetrics(context, stats)

    Column(
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(20.dp))
            .background(PaperBg)
            .border(2.dp, BauhausInk, RoundedCornerShape(20.dp))
            .padding(20.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text(
                text = "OPENRAMBLE // BAUSPIEL",
                style = Bauspiel.Typography.smallLabel.textStyle(),
                color = BauhausInk,
            )
            Text(
                text = stringResource(R.string.stats_dictations, stats.totalTakes),
                style = Bauspiel.Typography.meta.textStyle(),
                color = BauhausMuted,
            )
        }

        // Geometric Bauspiel block skyline scaled deterministically from daily numeric counts.
        val recent = if (stats.dailyActivity.isEmpty()) {
            listOf(max(1L, stats.totalWords))
        } else {
            stats.dailyActivity.takeLast(12).map { it.words }
        }
        val maxWords = max(1L, recent.maxOrNull() ?: 1L)
        val palette = listOf(BauhausVermilion, BauhausCobalt, BauhausOchre, BauhausInk)

        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(148.dp),
        ) {
            val baseY = size.height - 8f
            val maxH = (baseY - 26f).coerceAtLeast(32f)
            val cols = max(1, recent.size)
            val gap = 10f
            val colW = ((size.width - gap * (cols - 1)) / cols).coerceAtLeast(14f)

            recent.forEachIndexed { i, words ->
                val ratio = (words.toFloat() / maxWords.toFloat()).coerceIn(0.16f, 1f)
                val blockH = (maxH * ratio).coerceAtLeast(18f)
                val x = i * (colW + gap)
                val y = baseY - blockH
                val fill = palette[(i + (words % palette.size).toInt()) % palette.size]
                drawRect(color = fill, topLeft = Offset(x, y), size = Size(colW, blockH))

                val crownR = (colW * 0.36f).coerceIn(6f, 14f)
                when ((i + (words % 3L).toInt()) % 3) {
                    0 -> if (y > crownR * 2f + 4f) {
                        drawCircle(
                            color = palette[(i + 2) % 3],
                            radius = crownR,
                            center = Offset(x + colW / 2f, y - crownR - 4f),
                        )
                    }
                    1 -> if (y > 14f) {
                        drawRect(
                            color = BauhausInk,
                            topLeft = Offset(x, y - 12f),
                            size = Size(colW, 8f),
                        )
                    }
                    else -> {
                        drawArc(
                            color = PaperBg.copy(alpha = 0.4f),
                            startAngle = 180f,
                            sweepAngle = 180f,
                            useCenter = true,
                            topLeft = Offset(x + (colW - crownR * 2f) / 2f, y + 6f),
                            size = Size(crownR * 2f, crownR * 2f),
                        )
                    }
                }
            }
            // Ground plinth beam.
            drawRect(color = BauhausInk, topLeft = Offset(0f, baseY), size = Size(size.width, 6f))
        }

        // Two numbers to a row.
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            metrics.chunked(2).forEach { pair ->
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp), modifier = Modifier.fillMaxWidth()) {
                    pair.forEach { StatMetricBlock(it.label, it.value, Color(it.accent), Modifier.weight(1f)) }
                }
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text(
                text = "${stringResource(R.string.stats_note)} ${typingNote(context)}",
                style = Bauspiel.Typography.meta.textStyle(),
                color = BauhausMuted,
                modifier = Modifier.weight(1f),
            )
            InkButton(
                text = stringResource(R.string.action_share),
                onClick = {
                    shareBauspielStatsImage(context, stats)
                    onShared?.invoke()
                },
            )
        }
    }
}

private class StatMetric(val label: String, val value: String, val accent: Int)

/** The numbers of the card, on the screen and in the shared picture, with no units to translate. */
private fun statMetrics(context: Context, stats: RambleStats): List<StatMetric> {
    val vermilion = BauhausVermilion.toArgb()
    val cobalt = BauhausCobalt.toArgb()
    val ochre = BauhausOchre.toArgb()
    val ink = BauhausInk.toArgb()
    val speed = String.format(
        AppLanguage.locale(context), "%d (%.1f×)", stats.averageWpm().roundToLong(), stats.speedMultiplierVsTyping(),
    )
    return listOf(
        StatMetric(context.getString(R.string.stats_words), "${stats.totalWords}", vermilion),
        StatMetric(context.getString(R.string.stats_speed), speed, cobalt),
        StatMetric(
            context.getString(R.string.stats_time_saved), TimeFormatting.duration(stats.minutesReclaimed() * 60.0), ochre,
        ),
        StatMetric(
            context.getString(R.string.stats_days), "${stats.currentStreakDays} / ${stats.longestStreakDays}", ink,
        ),
        StatMetric(context.getString(R.string.stats_rescues), "${stats.totalRescues()}", cobalt),
        StatMetric(
            context.getString(R.string.stats_longest), TimeFormatting.duration(stats.longestUnbrokenSeconds), vermilion,
        ),
    )
}

/** What the speed and the saved time are measured against. */
private fun typingNote(context: Context): String =
    context.getString(R.string.stats_typing, RambleStats.TYPING_BASELINE_WPM.roundToInt())

@Composable
private fun StatMetricBlock(
    label: String,
    value: String,
    accent: Color,
    modifier: Modifier = Modifier,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier,
    ) {
        Box(
            modifier = Modifier
                .size(width = 6.dp, height = 32.dp)
                .background(accent),
        )
        Spacer(Modifier.width(10.dp))
        Column {
            Text(
                text = label,
                style = Bauspiel.Typography.meta.textStyle(),
                color = BauhausMuted,
            )
            Text(
                text = value,
                style = Bauspiel.Typography.heading.textStyle(),
                color = BauhausInk,
            )
        }
    }
}

/**
 * Renders the strictly numeric Bauspiel stats sculpture to a crisp local PNG and
 * hands it to Android's system Share sheet via FileProvider (zero network).
 */
fun shareBauspielStatsImage(context: Context, stats: RambleStats): File? {
    val width = 1280
    val height = 800
    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    val canvas = android.graphics.Canvas(bitmap)

    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    // Paper background + crisp Bauhaus frame.
    paint.color = 0xFFF7F4EC.toInt()
    canvas.drawRoundRect(RectF(0f, 0f, width.toFloat(), height.toFloat()), 32f, 32f, paint)
    paint.style = Paint.Style.STROKE
    paint.strokeWidth = 4f
    paint.color = 0xFF141414.toInt()
    canvas.drawRoundRect(RectF(20f, 20f, width - 20f, height - 20f), 20f, 20f, paint)
    paint.style = Paint.Style.FILL

    // Header
    paint.color = 0xFF141414.toInt()
    paint.textSize = 26f
    paint.typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
    canvas.drawText("OPENRAMBLE // BAUSPIEL", 56f, 88f, paint)

    // Sculpture area
    val sculptLeft = 56f
    val sculptW = 700f
    val sculptBottom = 640f
    val sculptMaxH = 440f
    val recent = if (stats.dailyActivity.isEmpty()) listOf(max(1L, stats.totalWords))
    else stats.dailyActivity.takeLast(12).map { it.words }
    val maxWords = max(1L, recent.maxOrNull() ?: 1L)
    val palette = intArrayOf(0xFFE03C28.toInt(), 0xFF1F56B8.toInt(), 0xFFF0B429.toInt(), 0xFF141414.toInt())
    val cols = max(1, recent.size)
    val gap = 14f
    val colW = max(22f, (sculptW - gap * (cols - 1)) / cols)

    recent.forEachIndexed { i, words ->
        val ratio = (words.toDouble() / maxWords.toDouble()).coerceIn(0.14, 1.0)
        val blockH = max(32f, (sculptMaxH * ratio).roundToInt().toFloat())
        val x = sculptLeft + i * (colW + gap)
        val y = sculptBottom - blockH
        paint.color = palette[(i + (words % palette.size).toInt()) % palette.size]
        canvas.drawRect(x, y, x + colW, sculptBottom, paint)
        val crownR = (colW / 2f).coerceIn(8f, 22f)
        if ((i + (words % 3L).toInt()) % 3 == 0 && y > 130f) {
            paint.color = palette[(i + 2) % 3]
            canvas.drawCircle(x + colW / 2f, y - crownR - 8f, crownR, paint)
        } else if ((i + (words % 3L).toInt()) % 3 == 1 && y > 120f) {
            paint.color = 0xFF141414.toInt()
            canvas.drawRect(x, y - 22f, x + colW, y - 8f, paint)
        }
    }
    paint.color = 0xFF141414.toInt()
    canvas.drawRect(sculptLeft, sculptBottom, sculptLeft + sculptW, sculptBottom + 12f, paint)

    // Right numeric stats panel
    val panelX = sculptLeft + sculptW + 56f
    val metrics = statMetrics(context, stats)
    metrics.forEachIndexed { idx, metric ->
        val rowY = 176f + idx * 88f
        paint.color = metric.accent
        canvas.drawRect(panelX, rowY - 26f, panelX + 14f, rowY + 28f, paint)
        paint.color = 0xFF555555.toInt()
        paint.textSize = 20f
        paint.typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        canvas.drawText(metric.label, panelX + 30f, rowY - 4f, paint)
        paint.color = 0xFF141414.toInt()
        paint.textSize = 36f
        paint.typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        canvas.drawText(metric.value, panelX + 30f, rowY + 34f, paint)
    }

    // Footer
    paint.color = 0xFF555555.toInt()
    paint.textSize = 22f
    paint.typeface = Typeface.create(Typeface.MONOSPACE, Typeface.NORMAL)
    canvas.drawText(
        "${context.getString(R.string.stats_note)} ${context.getString(R.string.stats_dictations, stats.totalTakes)}",
        56f,
        height - 82f,
        paint,
    )
    canvas.drawText(typingNote(context), 56f, height - 48f, paint)

    val exportsDir = File(context.cacheDir, "exports").apply { mkdirs() }
    val outFile = File(exportsDir, "openramble-stats.png")
    return runCatching {
        FileOutputStream(outFile).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", outFile)
        val share = Intent(Intent.ACTION_SEND).apply {
            type = "image/png"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(share, context.getString(R.string.stats_title)))
        outFile
    }.getOrNull()
}
