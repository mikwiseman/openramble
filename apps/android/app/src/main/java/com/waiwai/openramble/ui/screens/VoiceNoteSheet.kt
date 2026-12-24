package com.waiwai.openramble.ui.screens

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.Shortcut
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.model.WritingLine
import com.waiwai.openramble.system.AudioPlayer
import com.waiwai.openramble.ui.components.AnyText
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.OnShortcut
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PAGE_WIDTH
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.endsAtEdge
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.components.lettersEndAtEdge
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle

/**
 * Inline Voice-Note Reader sheet (#19): opens directly when an audio voice message
 * is shared to OpenRamble via `ACTION_SEND`, offering local playback, 1-tap Copy
 * (strictly marked `EXTRA_IS_SENSITIVE`), and Save / Open Take.
 */
@Composable
fun VoiceNoteSheet(
    takeId: String,
    dictation: DictationController,
    onOpenFullTake: (String) -> Unit,
    onDismiss: (keepInHistory: Boolean) -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val takes by dictation.store.takes.collectAsState()
    val temporary by dictation.store.temporary.collectAsState()
    val ui by dictation.ui.collectAsState()
    val shownOnce = temporary.firstOrNull { it.id == takeId }
    val take = shownOnce ?: takes.firstOrNull { it.id == takeId }
    val player = remember { AudioPlayer(context.applicationContext, scope) }
    val playback = player.state.collectAsState()
    val isPlaying by remember { derivedStateOf { playback.value.isPlaying } }

    DisposableEffect(Unit) {
        onDispose { player.stop() }
    }

    BackHandler { onDismiss(true) }

    // The page under the sheet hears no key: Ctrl+C and Space are for this message.
    OnShortcut { asked ->
        when (asked) {
            Shortcut.COPY -> take?.let(dictation::copyTake)
            Shortcut.PLAY -> take?.let(dictation.store::audioFileFor)?.let(player::toggle)
            else -> Unit
        }
        true
    }

    val shape = RoundedCornerShape(topStart = Bauspiel.Radius.large, topEnd = Bauspiel.Radius.large)
    Box(
        contentAlignment = Alignment.BottomCenter,
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.45f))
            // A touch beside the sheet must not lose words that are kept nowhere else.
            .pointerInput(shownOnce == null) { detectTapGestures { if (shownOnce == null) onDismiss(true) } },
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier
                // Below the clock, and beside the buttons or the camera of a phone on its side.
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
                .widthIn(max = PAGE_WIDTH)
                .fillMaxWidth()
                .clip(shape)
                .background(palette.sheet)
                .border(1.dp, palette.hairline, shape)
                // A touch on the words is not a touch beside them.
                .pointerInput(Unit) { detectTapGestures {} }
                .navigationBarsPadding()
                .padding(PAGE_EDGE),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    WholeWords(
                        text = stringResource(R.string.voice_note_title),
                        style = Bauspiel.Typography.heading.textStyle(),
                        color = palette.ink,
                    )
                    if (take != null && take.durationSec >= 0.5) {
                        Text(
                            text = "${TimeFormatting.duration(take.durationSec)} · ${stringResource(R.string.first_run_privacy)}",
                            style = Bauspiel.Typography.meta.textStyle(),
                            color = palette.secondary,
                        )
                    }
                }
                // Its length is known once the file has been read.
                val audioFile = remember(take?.audioFileName, take?.durationSec) { take?.let(dictation.store::audioFileFor) }
                if (audioFile != null) {
                    IconBlock(
                        iconRes = if (isPlaying) R.drawable.bs_il_pause else R.drawable.bs_il_play,
                        contentDesc = stringResource(if (isPlaying) R.string.action_pause else R.string.action_play),
                        onClick = { player.toggle(audioFile) },
                    )
                }
                IconBlock(
                    iconRes = R.drawable.bs_il_close,
                    contentDesc = stringResource(R.string.action_close),
                    onClick = { onDismiss(true) },
                    modifier = Modifier.endsAtEdge(),
                )
            }

            Box(
                modifier = Modifier
                    // The buttons under it keep their height, whatever the size of the text.
                    .weight(1f, fill = false)
                    .fillMaxWidth()
                    .heightIn(min = 100.dp, max = 340.dp)
                    .verticalScroll(rememberScrollState()),
            ) {
                when {
                    take == null || take.state == TakeState.WRITING -> {
                        val progress = take?.let { WritingLine.percent(ui.progressByTakeId[it.id]) }
                        val draft = take?.let { ui.draftsByTakeId[it.id] }
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                WritingDots(dotSize = 6.dp)
                                Text(
                                    text = progress?.let { labelResource(R.string.state_writing_progress, it) }
                                        ?: labelResource(R.string.state_writing_now),
                                    style = Bauspiel.Typography.label.textStyle(),
                                    color = palette.secondary,
                                )
                            }
                            if (!draft.isNullOrBlank()) {
                                AnyText(
                                    text = draft,
                                    style = Bauspiel.Typography.words.contentStyle(),
                                    color = palette.secondary,
                                )
                            }
                        }
                    }
                    take.state == TakeState.WRITTEN -> {
                        AnyText(
                            text = take.text,
                            style = Bauspiel.Typography.words.contentStyle(),
                            color = palette.ink,
                        )
                    }
                    take.state == TakeState.SILENT -> {
                        Text(
                            text = stringResource(R.string.take_nothing_heard),
                            style = Bauspiel.Typography.body.textStyle(),
                            color = palette.secondary,
                        )
                    }
                    take.state == TakeState.FAILED -> {
                        Text(
                            text = stringResource(Wording.failure(take.failure)),
                            style = Bauspiel.Typography.body.textStyle(),
                            color = palette.ink,
                        )
                    }
                }
            }

            if (take != null && take.hasWords) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    InkButton(
                        text = stringResource(R.string.action_copy),
                        onClick = { dictation.copyTake(take) },
                        modifier = Modifier.weight(1f),
                    )
                    if (shownOnce == null) {
                        SoftButton(
                            text = stringResource(R.string.action_save),
                            onClick = { onOpenFullTake(take.id) },
                            modifier = Modifier.weight(1f),
                        )
                    } else {
                        SoftButton(
                            text = stringResource(R.string.action_share),
                            onClick = {
                                val share = Intent(Intent.ACTION_SEND).apply {
                                    type = "text/plain"
                                    putExtra(Intent.EXTRA_TEXT, take.text)
                                }
                                runCatching { context.startActivity(Intent.createChooser(share, null)) }
                            },
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
                if (shownOnce == null) {
                    Row(
                        horizontalArrangement = Arrangement.End,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        QuietButton(
                            text = stringResource(R.string.action_discard),
                            onClick = { onDismiss(false) },
                            modifier = Modifier.lettersEndAtEdge(),
                        )
                    }
                }
            } else {
                Spacer(Modifier.height(4.dp))
            }
            if (shownOnce != null) {
                Text(
                    text = stringResource(R.string.file_shown_once_note),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.secondary,
                )
            }
        }
    }
}
