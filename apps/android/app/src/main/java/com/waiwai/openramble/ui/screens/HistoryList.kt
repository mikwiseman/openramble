package com.waiwai.openramble.ui.screens

import android.content.Intent
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.KeyboardState
import com.waiwai.openramble.model.Search
import com.waiwai.openramble.model.SearchFound
import com.waiwai.openramble.model.SearchHit
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeGrouping
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.model.WritingLine
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.labelCase
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPalette
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/** Long enough that a word being typed is not searched for letter by letter. */
private const val SEARCH_AFTER_MS = 120L

/** Everything that was said, newest first, or what a search finds in it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HistoryList(
    dictation: DictationController,
    ui: DictationUiState,
    takes: List<Take>,
    covers: Boolean,
    query: String,
    flaggedOnly: Boolean,
    onToggleFlaggedOnly: () -> Unit,
    onOpenTake: (String) -> Unit,
    onOpenStats: () -> Unit,
    state: LazyListState,
    bottomRoom: Dp,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val settingsState by dictation.settings.state.collectAsState()
    var keyboardState by remember { mutableStateOf(readKeyboardState(context)) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { keyboardState = readKeyboardState(context) }

    val words = dictation.statsStore.stats.collectAsState().value.totalWords
    val anyFlagged = remember(takes) { takes.any { !it.voiceLockSuppressed && it.hasFlags } }
    val listed = remember(takes, flaggedOnly, anyFlagged) {
        if (flaggedOnly && anyFlagged) TakeGrouping.filterFlagged(takes) else takes
    }
    val asks = query.isNotBlank()
    // The last answer stays on the page until the next one is ready.
    val found by produceState<SearchFound?>(null, takes, query) {
        if (!asks) {
            value = null
        } else {
            delay(SEARCH_AFTER_MS)
            value = withContext(Dispatchers.Default) { Search.find(takes, query) }
        }
    }
    val hits = remember(found) {
        found?.let { it.exact + it.related }.orEmpty().associateBy { it.id }
    }
    val groups = remember(listed, found) {
        val exact = found?.exact?.mapTo(HashSet()) { it.id }
        TakeGrouping.groupByDay(if (exact == null) listed else listed.filter { it.id in exact })
    }
    val similar = remember(listed, found) {
        val byId = listed.associateBy { it.id }
        found?.related.orEmpty().mapNotNull { byId[it.id] }
    }

    if (asks && found != null && groups.isEmpty() && similar.isEmpty()) {
        Box(contentAlignment = Alignment.Center, modifier = modifier.fillMaxSize().padding(32.dp)) {
            Text(
                text = labelResource(R.string.home_no_matches),
                style = Bauspiel.Typography.heading.textStyle(),
                color = palette.grey,
            )
        }
        return
    }

    val row: @Composable (Take) -> Unit = { take ->
        TakeRow(
            take = take,
            isCovered = take.voiceLockSuppressed || covers,
            progress = ui.progressByTakeId[take.id],
            draft = ui.draftsByTakeId[take.id],
            justKept = ui.recentlyKeptTakeId == take.id,
            hit = hits[take.id],
            onOpen = { onOpenTake(take.id) },
            onCopy = { dictation.copyTake(take) },
            onDelete = { dictation.deleteTake(take.id) },
            onRetry = { dictation.rewriteTake(take.id) },
        )
        HorizontalDivider(thickness = 1.dp, color = palette.divider)
    }

    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    LazyColumn(
        state = state,
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 8.dp, bottom = bottomRoom + navBottom),
        modifier = modifier.fillMaxSize(),
    ) {
        if (!asks) {
            item(key = "title") {
                // The buttons take a line of their own where the words are too long for one.
                FlowRow(
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = labelResource(R.string.history_title),
                        style = Bauspiel.Typography.title.textStyle(),
                        color = palette.ink,
                        maxLines = 1,
                        modifier = Modifier.weight(1f).align(Alignment.CenterVertically).padding(end = 8.dp),
                    )
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                    ) {
                        if (words > 0) {
                            Text(
                                text = wordCount(words),
                                style = Bauspiel.Typography.note.textStyle(),
                                color = palette.grey,
                                maxLines = 1,
                                modifier = Modifier
                                    .clickable(role = Role.Button, onClickLabel = stringResource(R.string.stats_title), onClick = onOpenStats)
                                    .padding(vertical = 14.dp),
                            )
                        }
                        if (anyFlagged) {
                            FilterPill(stringResource(R.string.history_flagged), selected = flaggedOnly, onClick = onToggleFlaggedOnly)
                        }
                    }
                }
            }
            if (keyboardState == KeyboardState.OFF && !settingsState.keyboardCardDismissed) {
                item(key = "keyboard") { KeyboardCard(onDismiss = dictation.settings::dismissKeyboardCard) }
            }
            if (covers && !settingsState.historyCoverNoteDismissed) {
                item(key = "cover-note") {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 12.dp)
                            .background(palette.soft, RoundedCornerShape(Bauspiel.Radius.block))
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.history_cover_note),
                            style = Bauspiel.Typography.note.textStyle(),
                            color = palette.grey,
                            modifier = Modifier.weight(1f),
                        )
                        Icon(
                            painter = painterResource(R.drawable.bs_ic_close_16),
                            contentDescription = stringResource(R.string.action_cancel),
                            tint = palette.grey,
                            modifier = Modifier
                                .size(18.dp)
                                .clickable { dictation.settings.dismissHistoryCoverNote() },
                        )
                    }
                }
            }
        }

        groups.forEach { group ->
            item(key = "header-${group.label}") {
                Text(
                    text = labelCase(Wording.dayLabel(context, group.label)),
                    style = Bauspiel.Typography.smallLabel.textStyle(),
                    color = palette.grey,
                    modifier = Modifier.padding(top = 20.dp, bottom = 4.dp),
                )
            }
            items(group.takes, key = { it.id }) { row(it) }
        }
        if (similar.isNotEmpty()) {
            item(key = "header-similar") {
                Text(
                    text = labelResource(R.string.history_similar),
                    style = Bauspiel.Typography.smallLabel.textStyle(),
                    color = palette.grey,
                    modifier = Modifier.padding(top = 28.dp, bottom = 4.dp),
                )
            }
            items(similar, key = { it.id }) { row(it) }
        }
    }
}

@Composable
private fun FilterPill(text: String, selected: Boolean, onClick: () -> Unit) {
    val palette = BauspielPaletteCurrent
    Text(
        text = text,
        style = Bauspiel.Typography.smallLabel.textStyle(),
        color = if (selected) palette.onInk else palette.ink,
        maxLines = 1,
        modifier = Modifier
            .clip(CircleShape)
            .background(if (selected) palette.ink else palette.soft)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { this.selected = selected }
            .padding(horizontal = 12.dp, vertical = 9.dp),
    )
}

/** Until the voice keyboard is on, says that it exists. */
@Composable
private fun KeyboardCard(onDismiss: () -> Unit) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    Column(
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 12.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(palette.card)
            .border(1.dp, palette.divider, RoundedCornerShape(16.dp))
            .padding(16.dp),
    ) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(
                text = stringResource(R.string.keyboard_card_title),
                style = Bauspiel.Typography.label.textStyle(),
                color = palette.ink,
                modifier = Modifier.weight(1f),
            )
            Icon(
                painter = painterResource(R.drawable.bs_ic_close_16),
                contentDescription = stringResource(R.string.action_cancel),
                tint = palette.grey,
                modifier = Modifier.size(20.dp).clickable(onClick = onDismiss),
            )
        }
        Text(
            text = stringResource(R.string.keyboard_card_body),
            style = Bauspiel.Typography.note.textStyle(),
            color = palette.grey,
        )
        SoftButton(
            text = stringResource(R.string.keyboard_card_action),
            onClick = {
                context.startActivity(
                    Intent(Settings.ACTION_INPUT_METHOD_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            },
            modifier = Modifier.padding(top = 8.dp),
        )
    }
}

/** The passage a search found, with the found words on ink. */
private fun foundWords(hit: SearchHit, palette: BauspielPalette): AnnotatedString = buildAnnotatedString {
    append(hit.snippet)
    hit.matches.forEach { (from, to) ->
        addStyle(SpanStyle(color = palette.onInk, background = palette.ink), from, to)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun TakeRow(
    take: Take,
    isCovered: Boolean,
    progress: Float?,
    draft: String?,
    justKept: Boolean,
    onOpen: () -> Unit,
    onCopy: () -> Unit,
    onDelete: () -> Unit,
    onRetry: () -> Unit,
    // The words around what was searched for, in place of the first lines.
    hit: SearchHit? = null,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    var menuExpanded by remember { mutableStateOf(false) }
    val coveredLabel = stringResource(R.string.history_covered_label)
    val meta = Wording.takeMeta(context, take)

    Box(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .combinedClickable(
                    onClick = onOpen,
                    onLongClick = { menuExpanded = true },
                )
                .semantics {
                    if (isCovered && take.state == TakeState.WRITTEN) {
                        contentDescription = "$coveredLabel, $meta"
                    }
                }
                .padding(vertical = 14.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = meta,
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.grey,
                )
                if (take.voiceLockSuppressed) {
                    Text(
                        text = stringResource(R.string.history_another_voice),
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.grey,
                        modifier = Modifier
                            .background(palette.soft, CircleShape)
                            .padding(horizontal = 8.dp, vertical = 2.dp),
                    )
                }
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

            when (take.state) {
                TakeState.WRITTEN -> {
                    Spacer(Modifier.height(6.dp))
                    if (isCovered) {
                        val firstFraction = (0.45f + (take.text.length.coerceIn(14, 90) / 180f)).coerceAtMost(0.92f)
                        val secondFraction = (firstFraction * 0.62f).coerceIn(0.26f, 0.72f)
                        Column(
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clearAndSetSemantics {},
                        ) {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(firstFraction)
                                    .height(10.dp)
                                    .background(palette.soft3, CircleShape),
                            )
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(secondFraction)
                                    .height(10.dp)
                                    .background(palette.soft3, CircleShape),
                            )
                        }
                    } else {
                        Text(
                            text = hit?.let { foundWords(it, palette) } ?: AnnotatedString(take.text),
                            style = Bauspiel.Typography.wordsSmall.contentStyle(),
                            color = palette.ink,
                            maxLines = if (hit == null) 2 else 4,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
                TakeState.WRITING -> {
                    if (!draft.isNullOrBlank() && !isCovered) {
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = draft,
                            style = Bauspiel.Typography.wordsSmall.contentStyle(),
                            color = palette.grey,
                            maxLines = 2,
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

        DropdownMenu(
            expanded = menuExpanded,
            onDismissRequest = { menuExpanded = false },
            shape = RoundedCornerShape(Bauspiel.Radius.pane),
            containerColor = palette.card,
        ) {
            if (take.hasWords && !isCovered) {
                DropdownMenuItem(
                    text = { Text(stringResource(R.string.action_copy), style = Bauspiel.Typography.body.textStyle(), color = palette.ink) },
                    leadingIcon = {
                        Icon(painterResource(R.drawable.bs_il_copy), null, tint = palette.ink, modifier = Modifier.size(18.dp))
                    },
                    onClick = {
                        menuExpanded = false
                        onCopy()
                    },
                )
            }
            DropdownMenuItem(
                text = { Text(stringResource(R.string.action_delete), style = Bauspiel.Typography.body.textStyle(), color = palette.danger) },
                leadingIcon = {
                    Icon(painterResource(R.drawable.bs_il_delete), null, tint = palette.danger, modifier = Modifier.size(18.dp))
                },
                onClick = {
                    menuExpanded = false
                    onDelete()
                },
            )
        }
    }
}

private fun readKeyboardState(context: android.content.Context): KeyboardState {
    val imm = context.getSystemService(InputMethodManager::class.java) ?: return KeyboardState.OFF
    val enabled = imm.enabledInputMethodList.map { it.id }
    val current = Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
    return KeyboardState.of(enabled, current, context.packageName)
}
