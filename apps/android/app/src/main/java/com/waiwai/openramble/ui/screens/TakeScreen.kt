package com.waiwai.openramble.ui.screens

import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.WordsSize
import com.waiwai.openramble.system.AudioPlayer
import com.waiwai.openramble.ui.components.CopyBlock
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay

/**
 * One take on its own page: words sized to their length, word-synced audio
 * playback (tap any word to hear it), inline editing, copy, share, and rewrite.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TakeScreen(
    takeId: String,
    dictation: DictationController,
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val takes by dictation.store.takes.collectAsState()
    val take = takes.firstOrNull { it.id == takeId }

    val player = remember { AudioPlayer(scope) }
    val playback by player.state.collectAsState()

    DisposableEffect(Unit) {
        onDispose { player.stop() }
    }

    if (take == null) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .fillMaxSize()
                .background(palette.page),
        ) {
            Text("deleted", style = Bauspiel.Typography.title.textStyle(), color = palette.grey)
        }
        return
    }

    var editing by remember(take.id) { mutableStateOf(false) }
    var draftText by remember(take.id) { mutableStateOf(take.text) }
    var confirmDelete by remember { mutableStateOf(false) }

    LaunchedEffect(take.text, editing) {
        if (!editing) draftText = take.text
    }

    // Auto-save edits 600 ms after typing pauses
    LaunchedEffect(draftText, editing) {
        if (editing && draftText != take.text) {
            delay(600L)
            dictation.store.update(take.id) { it.copy(text = draftText) }
        }
    }

    val audioFile = remember(take.audioFileName) { dictation.store.audioFileFor(take) }
    val wordRole = when (WordsSize.forText(take.text)) {
        WordsSize.LARGE -> Bauspiel.Typography.wordsLarge
        WordsSize.MEDIUM -> Bauspiel.Typography.words
        WordsSize.SMALL -> Bauspiel.Typography.wordsSmall
    }

    fun shareText() {
        if (draftText.isBlank()) return
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, draftText)
        }
        context.startActivity(Intent.createChooser(intent, "Share Text"))
    }

    fun shareAudio() {
        val file = audioFile ?: return
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "audio/wav"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(intent, "Share Audio"))
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        // Top toolbar
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            IconBlock(
                iconRes = R.drawable.bs_ic_back,
                contentDesc = "Back",
                onClick = {
                    if (editing && draftText != take.text) {
                        dictation.store.update(take.id) { it.copy(text = draftText) }
                    }
                    onBack()
                },
            )
            Column(
                modifier = Modifier
                    .weight(1f)
                    .padding(horizontal = 8.dp),
            ) {
                Text(
                    text = take.metaLabel(),
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.grey,
                )
            }
            if (take.hasWords) {
                if (editing) {
                    InkButton(
                        text = "done",
                        onClick = {
                            dictation.store.update(take.id) { it.copy(text = draftText) }
                            editing = false
                        },
                    )
                } else {
                    IconBlock(
                        iconRes = R.drawable.bs_ic_edit,
                        contentDesc = "Edit",
                        onClick = { editing = true },
                    )
                    CopyBlock(onCopy = { dictation.copyTake(take) })
                    IconBlock(
                        iconRes = R.drawable.bs_ic_share,
                        contentDesc = "Share",
                        onClick = { shareText() },
                    )
                }
            }
        }

        // Words body
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = 16.dp),
        ) {
            when {
                take.state == TakeState.WRITING -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        WritingDots(dotSize = 6.dp)
                        Text(
                            text = "writing…",
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.ink,
                        )
                    }
                }
                editing -> {
                    BasicTextField(
                        value = draftText,
                        onValueChange = { draftText = it },
                        textStyle = wordRole.textStyle().copy(color = palette.ink),
                        cursorBrush = SolidColor(palette.ink),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                take.state == TakeState.WRITTEN && take.words.isNotEmpty() && audioFile != null -> {
                    // Word-synced view: tap any word to jump audio right to it; spoken words turn ink.
                    val isActivePlayback = playback.isPlaying || playback.positionSec > 0.0
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        take.words.forEach { w ->
                            val spoken = !isActivePlayback || playback.positionSec >= w.startSec
                            val isCurrent = isActivePlayback &&
                                playback.positionSec >= w.startSec &&
                                playback.positionSec <= w.endSec + 0.15
                            Text(
                                text = w.text,
                                style = wordRole.textStyle(),
                                color = if (spoken) palette.ink else palette.grey,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(Bauspiel.Radius.block))
                                    .background(if (isCurrent) palette.soft else androidx.compose.ui.graphics.Color.Transparent)
                                    .clickable { player.playFrom(audioFile, w.startSec) }
                                    .padding(horizontal = 2.dp),
                            )
                        }
                    }
                    Spacer(Modifier.height(16.dp))
                    Text(
                        text = "Tap any word to hear it.",
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.grey,
                    )
                }
                take.state == TakeState.WRITTEN -> {
                    Text(
                        text = take.text,
                        style = wordRole.textStyle(),
                        color = palette.ink,
                    )
                }
                take.state == TakeState.SILENT -> {
                    Text(
                        text = "nothing heard.",
                        style = Bauspiel.Typography.heading.textStyle(),
                        color = palette.grey,
                    )
                }
                take.state == TakeState.FAILED -> {
                    Text(
                        text = take.errorDetail ?: "The words could not be written.",
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                    Spacer(Modifier.height(12.dp))
                    SoftButton(text = "try again", onClick = { dictation.rewriteTake(take.id) })
                }
            }
        }

        // Audio player + bottom actions
        if (!editing) {
            HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (audioFile != null) {
                    val total = (if (playback.durationSec > 0.0) playback.durationSec else take.durationSec)
                        .coerceAtLeast(0.1)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        IconBlock(
                            iconRes = if (playback.isPlaying) R.drawable.bs_ic_pause else R.drawable.bs_ic_play,
                            contentDesc = if (playback.isPlaying) "Pause" else "Play",
                            onClick = { player.toggle(audioFile) },
                        )
                        BauspielScrubber(
                            fraction = (playback.positionSec / total).toFloat().coerceIn(0f, 1f),
                            onSeek = { frac -> player.seekTo(audioFile, frac * total) },
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            text = TimeFormatting.duration(
                                if (playback.isPlaying || playback.positionSec > 0.0) playback.positionSec else total,
                            ),
                            style = Bauspiel.Typography.meta.textStyle(),
                            color = palette.grey,
                        )
                    }
                }

                Row(
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (audioFile != null) {
                            QuietButton(text = "write again", onClick = { dictation.rewriteTake(take.id) })
                            QuietButton(text = "share audio", onClick = { shareAudio() })
                        }
                    }
                    QuietButton(text = "delete", onClick = { confirmDelete = true })
                }
            }
        }
    }

    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            containerColor = palette.page,
            title = {
                Text(
                    "delete take?",
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                Text(
                    "The words and recording will be removed from this phone.",
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.grey,
                )
            },
            confirmButton = {
                InkButton(
                    text = "delete",
                    onClick = {
                        confirmDelete = false
                        player.stop()
                        dictation.store.delete(take.id)
                        onBack()
                    },
                )
            },
            dismissButton = {
                QuietButton(text = "cancel", onClick = { confirmDelete = false })
            },
        )
    }
}

@Composable
private fun BauspielScrubber(
    fraction: Float,
    onSeek: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    val density = LocalDensity.current
    var widthPx by remember { mutableStateOf(1f) }
    val clamped = fraction.coerceIn(0f, 1f)
    val thumbSize = 14.dp
    val thumbPx = with(density) { thumbSize.toPx() }

    Box(
        contentAlignment = Alignment.CenterStart,
        modifier = modifier
            .height(36.dp)
            .onSizeChanged { widthPx = it.width.toFloat().coerceAtLeast(1f) }
            .pointerInput(onSeek) {
                detectTapGestures { offset ->
                    onSeek((offset.x / widthPx).coerceIn(0f, 1f))
                }
            }
            .pointerInput(onSeek) {
                detectHorizontalDragGestures { change, _ ->
                    change.consume()
                    onSeek((change.position.x / widthPx).coerceIn(0f, 1f))
                }
            },
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(4.dp)
                .clip(RoundedCornerShape(Bauspiel.Radius.small))
                .background(palette.soft3),
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth(clamped)
                    .fillMaxHeight()
                    .background(palette.ink),
            )
        }
        val travelDp = with(density) { ((widthPx - thumbPx).coerceAtLeast(0f) * clamped).toDp() }
        Box(
            modifier = Modifier
                .padding(start = travelDp)
                .size(thumbSize)
                .clip(RoundedCornerShape(Bauspiel.Radius.block))
                .background(palette.ink),
        )
    }
}
