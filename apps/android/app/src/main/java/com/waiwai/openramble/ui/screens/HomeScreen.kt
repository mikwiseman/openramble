package com.waiwai.openramble.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeGrouping
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.model.WritingLine
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.CircleActionButton
import com.waiwai.openramble.ui.components.CopyBlock
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.NoticeCapsule
import com.waiwai.openramble.ui.components.RecordBlock
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SkylineView
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.labelCase
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle

@Composable
fun HomeScreen(
    dictation: DictationController,
    onToggleRecord: () -> Unit,
    onOpenTake: (String) -> Unit,
    onOpenAudioFile: () -> Unit,
    onOpenGuide: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenMicPermission: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val ui by dictation.ui.collectAsState()
    val takes by dictation.store.takes.collectAsState()

    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var showMoreMenu by remember { mutableStateOf(false) }

    val filtered = remember(takes, query, searching) {
        if (searching && query.isNotBlank()) TakeGrouping.filter(takes, query) else takes
    }
    val groups = remember(filtered) { TakeGrouping.groupByDay(filtered) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // Optional search bar
            if (searching && !ui.isRecording) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp, vertical = 8.dp),
                ) {
                    FieldBlock(
                        value = query,
                        onValueChange = { query = it },
                        placeholder = stringResource(R.string.home_search_placeholder),
                        modifier = Modifier.weight(1f),
                    )
                    IconBlock(
                        iconRes = R.drawable.bs_ic_close,
                        contentDesc = stringResource(R.string.home_close_search),
                        onClick = {
                            query = ""
                            searching = false
                        },
                    )
                }
            }

            // Main content area
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
            ) {
                when {
                    ui.isRecording -> {
                        LiveListeningStage(
                            heights = ui.skylineHeights,
                            liveDraft = ui.liveDraft,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                    takes.isEmpty() -> {
                        EmptyPage(modifier = Modifier.fillMaxSize())
                    }
                    groups.isEmpty() -> {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(32.dp),
                        ) {
                            Text(
                                text = labelResource(R.string.home_no_matches),
                                style = Bauspiel.Typography.heading.textStyle(),
                                color = palette.grey,
                            )
                        }
                    }
                    ui.isRecording -> {
                        // Start clean: while recording, never display earlier dictations.
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(horizontal = 24.dp),
                        ) {
                            if (ui.liveDraft.isNotBlank()) {
                                Text(
                                    text = ui.liveDraft,
                                    style = Bauspiel.Typography.words.contentStyle(),
                                    color = palette.ink,
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                        }
                    }
                    else -> {
                        LazyColumn(
                            contentPadding = PaddingValues(
                                start = 20.dp,
                                end = 20.dp,
                                top = 16.dp,
                                bottom = 24.dp,
                            ),
                            modifier = Modifier.fillMaxSize(),
                        ) {
                            groups.forEach { group ->
                                item(key = "header-${group.label}") {
                                    Text(
                                        text = labelCase(Wording.dayLabel(context, group.label)),
                                        style = Bauspiel.Typography.smallLabel.textStyle(),
                                        color = palette.grey,
                                        modifier = Modifier.padding(top = 12.dp, bottom = 8.dp),
                                    )
                                }
                                items(group.takes, key = { it.id }) { take ->
                                    TakeRow(
                                        take = take,
                                        progress = ui.progressByTakeId[take.id],
                                        draft = ui.draftsByTakeId[take.id],
                                        justKept = ui.recentlyKeptTakeId == take.id,
                                        onOpen = { onOpenTake(take.id) },
                                        onCopy = { dictation.copyTake(take) },
                                        onRetry = { dictation.rewriteTake(take.id) },
                                    )
                                    HorizontalDivider(
                                        thickness = 1.dp,
                                        color = palette.divider,
                                    )
                                }
                            }
                        }
                    }
                }

                // Floating notice capsule above bottom controls
                ui.notice?.let { notice ->
                    Box(
                        contentAlignment = Alignment.BottomCenter,
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .padding(bottom = 12.dp, start = 16.dp, end = 16.dp),
                    ) {
                        NoticeCapsule(
                            notice = notice,
                            onDismiss = { dictation.clearNotice() },
                            onAction = onOpenMicPermission,
                            actionLabel = stringResource(R.string.action_allow),
                        )
                    }
                }
            }

            // Bottom thumb bar
            if (ui.isRecording) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 24.dp, vertical = 14.dp),
                ) {
                    Box(
                        contentAlignment = Alignment.CenterStart,
                        modifier = Modifier.weight(1f),
                    ) {
                        CircleActionButton(
                            iconRes = R.drawable.bs_ic_close,
                            contentDesc = stringResource(R.string.action_discard),
                            diameter = 48.dp,
                            onClick = { dictation.discardRecording() },
                        )
                    }
                    RecordBlock(
                        recording = true,
                        onClick = onToggleRecord,
                    )
                    Box(
                        contentAlignment = Alignment.CenterEnd,
                        modifier = Modifier.weight(1f),
                    ) {
                        Text(
                            text = TimeFormatting.duration(ui.elapsedSec),
                            modifier = Modifier.clearAndSetSemantics {},
                            style = Bauspiel.Typography.timer.textStyle(),
                            color = palette.ink,
                        )
                    }
                }
            } else {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterHorizontally),
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 14.dp),
                ) {
                    CircleActionButton(
                        iconRes = R.drawable.bs_ic_search,
                        contentDesc = stringResource(R.string.action_search),
                        onClick = {
                            searching = !searching
                            if (!searching) query = ""
                        },
                    )
                    RecordBlock(
                        recording = false,
                        onClick = onToggleRecord,
                    )
                    Box {
                        CircleActionButton(
                            iconRes = R.drawable.bs_ic_more,
                            contentDesc = stringResource(R.string.action_more),
                            onClick = { showMoreMenu = true },
                        )
                        DropdownMenu(
                            expanded = showMoreMenu,
                            onDismissRequest = { showMoreMenu = false },
                            shape = RoundedCornerShape(Bauspiel.Radius.pane),
                            containerColor = palette.card,
                        ) {
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        text = stringResource(R.string.home_menu_open_file),
                                        style = Bauspiel.Typography.body.textStyle(),
                                        color = palette.ink,
                                    )
                                },
                                leadingIcon = {
                                    Icon(
                                        painter = painterResource(R.drawable.bs_ic_file),
                                        contentDescription = null,
                                        tint = palette.ink,
                                        modifier = Modifier.size(18.dp),
                                    )
                                },
                                onClick = {
                                    showMoreMenu = false
                                    onOpenAudioFile()
                                },
                            )
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        text = stringResource(R.string.guide_title),
                                        style = Bauspiel.Typography.body.textStyle(),
                                        color = palette.ink,
                                    )
                                },
                                leadingIcon = {
                                    Icon(
                                        painter = painterResource(R.drawable.bs_ic_info),
                                        contentDescription = null,
                                        tint = palette.ink,
                                        modifier = Modifier.size(18.dp),
                                    )
                                },
                                onClick = {
                                    showMoreMenu = false
                                    onOpenGuide()
                                },
                            )
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        text = stringResource(R.string.settings_title),
                                        style = Bauspiel.Typography.body.textStyle(),
                                        color = palette.ink,
                                    )
                                },
                                leadingIcon = {
                                    Icon(
                                        painter = painterResource(R.drawable.bs_ic_settings),
                                        contentDescription = null,
                                        tint = palette.ink,
                                        modifier = Modifier.size(18.dp),
                                    )
                                },
                                onClick = {
                                    showMoreMenu = false
                                    onOpenSettings()
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun EmptyPage(modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        modifier = modifier.padding(horizontal = 32.dp),
    ) {
        Text(
            text = labelResource(R.string.home_empty_title),
            style = Bauspiel.Typography.display.textStyle(),
            color = palette.ink,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(10.dp))
        Text(
            text = stringResource(R.string.home_empty_note),
            style = Bauspiel.Typography.note.textStyle(),
            color = palette.grey,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun LiveListeningStage(
    heights: List<Int>,
    liveDraft: String,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        modifier = modifier.padding(horizontal = 24.dp),
    ) {
        SkylineView(heights = heights, size = 64.dp)
        Spacer(Modifier.height(24.dp))
        Text(
            text = labelResource(R.string.state_listening),
            style = Bauspiel.Typography.label.textStyle(),
            color = palette.secondary,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        )
        if (liveDraft.isNotBlank()) {
            Spacer(Modifier.height(16.dp))
            Text(
                text = liveDraft,
                style = Bauspiel.Typography.words.contentStyle(),
                color = palette.ink,
                textAlign = TextAlign.Start,
                maxLines = 8,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun TakeRow(
    take: Take,
    progress: Float?,
    draft: String?,
    justKept: Boolean,
    onOpen: () -> Unit,
    onCopy: () -> Unit,
    onRetry: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onOpen)
            .padding(vertical = 16.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.weight(1f),
            ) {
                Text(
                    text = Wording.takeMeta(context, take),
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.grey,
                )
                when (take.state) {
                    TakeState.WRITTEN -> if (justKept) {
                        SignView(BauspielSign.DONE, size = 14.dp)
                        Text(
                            text = labelResource(R.string.state_kept),
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.ink,
                        )
                    }
                    TakeState.WRITING -> {
                        WritingDots(dotSize = 4.dp)
                        Text(
                            text = WritingLine.percent(progress)
                                ?.let { labelResource(R.string.state_writing_progress, it) }
                                ?: labelResource(R.string.state_writing),
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.ink,
                        )
                    }
                    TakeState.SILENT -> {
                        Text(
                            text = labelResource(R.string.state_nothing_heard),
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.grey,
                        )
                    }
                    TakeState.FAILED -> {
                        SignView(BauspielSign.NEEDS_YOU, size = 14.dp)
                        Text(
                            text = labelResource(R.string.state_not_written),
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.ink,
                        )
                    }
                }
            }
            if (take.hasWords && !take.voiceLockSuppressed) {
                CopyBlock(onCopy = onCopy)
            }
        }

        when (take.state) {
            TakeState.WRITTEN -> {
                Spacer(Modifier.height(4.dp))
                if (take.voiceLockSuppressed) {
                    Text(
                        text = stringResource(R.string.notice_voice_lock_ignored),
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                        modifier = Modifier.fillMaxWidth(),
                    )
                } else {
                    // Full width, so a short take sits on the side its own script starts from.
                    Text(
                        text = take.text,
                        style = Bauspiel.Typography.wordsSmall.contentStyle(),
                        color = palette.ink,
                        maxLines = 8,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
            TakeState.WRITING -> {
                if (!draft.isNullOrBlank()) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        text = draft,
                        style = Bauspiel.Typography.wordsSmall.contentStyle(),
                        color = palette.grey,
                        maxLines = 8,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
            TakeState.SILENT -> Unit
            TakeState.FAILED -> {
                Spacer(Modifier.height(8.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = stringResource(Wording.failure(take.failure)),
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                        modifier = Modifier.weight(1f),
                    )
                    if (take.audioFileName != null) {
                        Spacer(Modifier.width(12.dp))
                        SoftButton(text = stringResource(R.string.action_try_again), onClick = onRetry)
                    }
                }
            }
        }
    }
}
