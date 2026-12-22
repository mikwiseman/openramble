package com.waiwai.openramble.ui.screens

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.waiwai.openramble.R
import com.waiwai.openramble.model.Numbers
import com.waiwai.openramble.model.RambleStats
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.ui.components.DayField
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.PageTitle
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.endsAtEdge
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.time.LocalDate
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/** "87,290 words". */
@Composable
internal fun wordCount(words: Long): String =
    pluralStringResource(R.plurals.stats_words, words.coerceAtMost(Int.MAX_VALUE.toLong()).toInt(), Wording.number(LocalContext.current, words))

/**
 * What a person has dictated, as a field with one reed for every day. A finger
 * that moves through the field reads the days out.
 */
@Composable
internal fun NumbersScreen(stats: RambleStats, onBack: () -> Unit) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val numbers = remember(stats) { stats.numbers(LocalDate.now()) }
    var day by rememberSaveable { mutableStateOf<Int?>(null) }
    val all = wordCount(numbers.words)
    val picture = rememberGraphicsLayer()
    val scope = rememberCoroutineScope()

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.fillMaxSize().background(palette.page).statusBarsPadding().navigationBarsPadding(),
    ) {
        PageBar(
            onBack = onBack,
            trailing = {
                IconBlock(
                    iconRes = R.drawable.bs_il_share,
                    contentDesc = stringResource(R.string.action_share),
                    onClick = { scope.launch { share(context, picture, all) } },
                    modifier = Modifier.endsAtEdge(),
                )
            },
        ) {
            day?.let {
                Text(
                    text = Wording.longDay(context, numbers.dateOf(it)),
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            } ?: PageTitle(stringResource(R.string.stats_title))
        }
        Box(contentAlignment = Alignment.TopCenter, modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            NumbersPage(numbers, day, onDay = { day = it }, modifier = Modifier.signedPicture(picture))
        }
    }
}

@Composable
private fun NumbersPage(numbers: Numbers, day: Int?, onDay: (Int?) -> Unit, modifier: Modifier) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val title = stringResource(R.string.stats_title)
    val shown = day ?: numbers.days.lastIndex
    val spoken = "${Wording.longDay(context, numbers.dateOf(shown))}, ${wordCount(numbers.days[shown])}"
    Column(modifier.padding(horizontal = PAGE_EDGE, vertical = 8.dp)) {
        BigCount(day?.let { numbers.days[it] } ?: numbers.words)
        DayField(
            words = numbers.days,
            day = day,
            onDay = onDay,
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 16.dp)
                .height(220.dp)
                .semantics {
                    contentDescription = title
                    stateDescription = spoken
                    progressBarRangeInfo =
                        ProgressBarRangeInfo(shown.toFloat(), 0f..numbers.days.lastIndex.toFloat(), numbers.days.size - 2)
                    setProgress { onDay(it.roundToInt().coerceIn(numbers.days.indices)); true }
                },
        )
        Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth().padding(top = 8.dp)) {
            for (end in listOf(Wording.shortDay(context, numbers.dateOf(0)), stringResource(R.string.day_today))) {
                Text(end, style = Bauspiel.Typography.meta.textStyle(), color = palette.grey)
            }
        }
        Column(Modifier.padding(top = 24.dp)) {
            Fact(stringResource(R.string.stats_time_saved), Wording.span(context, numbers.minutesSaved))
            Fact(stringResource(R.string.stats_speed), Wording.number(context, numbers.wordsPerMinute.roundToLong()))
            Fact(stringResource(R.string.stats_days), Wording.number(context, numbers.daysInARow.toLong()))
        }
        val typing = Wording.number(context, RambleStats.TYPING_WORDS_PER_MINUTE.toLong())
        Text(
            text = "${stringResource(R.string.stats_typing, typing)} ${stringResource(R.string.stats_note)}",
            style = Bauspiel.Typography.meta.textStyle(),
            color = palette.grey,
            modifier = Modifier.padding(top = 16.dp),
        )
    }
}

/** The number large, and its word small beside it, in the order of the language. */
@Composable
private fun BigCount(words: Long) {
    val palette = BauspielPaletteCurrent
    val number = Wording.number(LocalContext.current, words)
    val text = wordCount(words)
    val large = SpanStyle(fontSize = 56.sp, letterSpacing = (-1.1).sp, color = palette.ink)
    Text(
        text = buildAnnotatedString {
            append(text.substringBefore(number))
            withStyle(large) { append(number) }
            append(text.substringAfter(number))
        },
        style = Bauspiel.Typography.heading.textStyle().copy(lineHeight = TextUnit.Unspecified),
        color = palette.grey,
    )
}

@Composable
private fun Fact(name: String, value: String) {
    val palette = BauspielPaletteCurrent
    HorizontalDivider(thickness = 1.dp, color = palette.divider)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(16.dp),
        modifier = Modifier.fillMaxWidth().padding(vertical = 14.dp).semantics(mergeDescendants = true) {},
    ) {
        WholeWords(name, style = Bauspiel.Typography.note.textStyle(), color = palette.grey, modifier = Modifier.weight(1f))
        Text(value, style = Bauspiel.Typography.heading.textStyle(), color = palette.ink)
    }
}

/** Keeps in [layer] what is drawn here, as a picture on paper that says where it is from. */
@Composable
private fun Modifier.signedPicture(layer: GraphicsLayer): Modifier {
    val palette = BauspielPaletteCurrent
    val name = rememberTextMeasurer().measure("ramble.is", Bauspiel.Typography.label.textStyle().copy(color = palette.ink))
    return drawWithContent {
        // Everything is measured before the recording, which has a size of its own.
        val margin = PAGE_EDGE.toPx()
        val dot = 5.dp.toPx()
        val gap = 8.dp.toPx()
        val start = if (layoutDirection == LayoutDirection.Rtl) size.width - margin - name.size.width - gap - dot * 2 else margin
        val top = size.height + gap
        layer.record(IntSize(size.width.roundToInt(), (top + name.size.height + margin).roundToInt())) {
            drawRect(palette.page)
            this@drawWithContent.drawContent()
            drawCircle(Bauspiel.Brand.dot, dot, Offset(start + dot, top + name.size.height / 2f))
            drawText(name, topLeft = Offset(start + dot * 2 + gap, top))
        }
        clipRect { drawLayer(layer) }
    }
}

/** Hands the page to the system's share sheet: as a picture, or, with no room to keep one, in [words]. */
private suspend fun share(context: Context, picture: GraphicsLayer, words: String) {
    val file = File(context.cacheDir, "exports/ramble.png")
    val send = Intent(Intent.ACTION_SEND)
    runCatching {
        val bitmap = picture.toImageBitmap().asAndroidBitmap()
        withContext(Dispatchers.IO) {
            file.parentFile?.mkdirs()
            file.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        }
    }.onSuccess {
        send.type = "image/png"
        send.putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file))
        send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }.onFailure {
        send.type = "text/plain"
        send.putExtra(Intent.EXTRA_TEXT, "$words, ramble.is")
    }
    context.startActivity(Intent.createChooser(send, null))
}
