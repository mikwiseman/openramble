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
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.paddingFromBaseline
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.minimumInteractiveComponentSize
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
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
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.KeepDictations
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
import com.waiwai.openramble.ui.components.Beside
import com.waiwai.openramble.ui.components.DismissMark
import com.waiwai.openramble.ui.components.LINE_ROOM
import com.waiwai.openramble.ui.components.Menu
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.TakeLine
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.labelCase
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.components.pageEdge
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPalette
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.balancedStyle
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File
import java.time.LocalDate
import java.time.ZoneId

/** Long enough that a word being typed is not searched for letter by letter. */
private const val SEARCH_AFTER_MS = 120L

/** Letters. A row shows two lines, and to find out where those end an hour of speech was laid out whole. */
private const val PREVIEW = 1_000

/** Rows that leave the screen are used again for the ones that come, and not for the headings between them. */
private const val TAKE_ROW = "take"

/** Everything that was said, newest first, or what a search finds in it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HistoryList(
    dictation: DictationController,
    ui: DictationUiState,
    takes: List<Take>,
    covers: Boolean,
    searching: Boolean,
    query: String,
    flaggedOnly: Boolean,
    onToggleFlaggedOnly: () -> Unit,
    onOpenTake: (String) -> Unit,
    /** On all devices of the person. */
    totalWords: Long,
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
                color = palette.secondary,
            )
        }
        return
    }

    val lineEdge = lineEdge()
    val row: @Composable (Take) -> Unit = { take ->
        TakeRow(
            take = take,
            sound = { dictation.store.audioFileFor(take) },
            lineEdge = lineEdge,
            isCovered = take.voiceLockSuppressed || covers,
            goesWithTheApp = settingsState.keepDictations == KeepDictations.NEVER &&
                (take.voiceLockSuppressed || take.state == TakeState.SILENT),
            progress = ui.progressByTakeId[take.id],
            draft = ui.draftsByTakeId[take.id],
            justKept = ui.recentlyKeptTakeId == take.id,
            isNew = ui.recentlyKeptTakeId == take.id || ui.stageResult?.id == take.id,
            hit = hits[take.id],
            onOpen = { onOpenTake(take.id) },
            onCopy = { dictation.copyTake(take) },
            onDelete = { dictation.deleteTake(take.id) },
            onRetry = { dictation.rewriteTake(take.id) },
        )
        HorizontalDivider(thickness = 1.dp, color = palette.hairline)
    }

    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    LazyColumn(
        state = state,
        contentPadding = PaddingValues(start = pageEdge(), end = pageEdge(), top = 8.dp, bottom = bottomRoom + navBottom),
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
                    FlowRow(
                        itemVerticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                    ) {
                        if (totalWords > 0) {
                            Text(
                                text = wordCount(totalWords),
                                style = Bauspiel.Typography.note.textStyle(),
                                color = palette.secondary,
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
            if (keyboardState == KeyboardState.OFF && !settingsState.keyboardCardDismissed && !searching) {
                item(key = "keyboard") { KeyboardCard(onDismiss = dictation.settings::dismissKeyboardCard) }
            }
            if (covers && !settingsState.historyCoverNoteDismissed && !searching) {
                item(key = "cover-note") {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 12.dp)
                            .background(palette.well, RoundedCornerShape(Bauspiel.Radius.block))
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.history_cover_note),
                            style = Bauspiel.Typography.note.textStyle(),
                            color = palette.secondary,
                            modifier = Modifier.weight(1f),
                        )
                        DismissMark(stringResource(R.string.action_close), dictation.settings::dismissHistoryCoverNote)
                    }
                }
            }
        }

        groups.forEach { group ->
            item(key = "header-${group.label}", contentType = "header") {
                Text(
                    text = labelCase(Wording.dayLabel(context, group.label)),
                    style = Bauspiel.Typography.smallLabel.textStyle(),
                    color = palette.secondary,
                    modifier = Modifier.padding(top = 20.dp, bottom = 4.dp),
                )
            }
            items(group.takes, key = { it.id }, contentType = { TAKE_ROW }) { row(it) }
        }
        if (similar.isNotEmpty()) {
            item(key = "header-similar") {
                Text(
                    text = labelResource(R.string.history_similar),
                    style = Bauspiel.Typography.smallLabel.textStyle(),
                    color = palette.secondary,
                    modifier = Modifier.padding(top = 28.dp, bottom = 4.dp),
                )
            }
            items(similar, key = { it.id }, contentType = { TAKE_ROW }) { row(it) }
        }
    }
}

@Composable
private fun FilterPill(text: String, selected: Boolean, onClick: () -> Unit) {
    val palette = BauspielPaletteCurrent
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .minimumInteractiveComponentSize()
            .clip(CircleShape)
            .background(if (selected) palette.ink else palette.well)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { this.selected = selected }
            .heightIn(min = Bauspiel.Size.iconBlock)
            .padding(horizontal = 12.dp),
    ) {
        Text(
            text = text,
            style = Bauspiel.Typography.smallLabel.textStyle(),
            color = if (selected) palette.onInk else palette.ink,
            maxLines = 1,
        )
    }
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
            .clip(RoundedCornerShape(Bauspiel.Radius.pane))
            .background(palette.well)
            .border(1.dp, palette.hairline, RoundedCornerShape(Bauspiel.Radius.pane))
            .padding(16.dp),
    ) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            WholeWords(
                text = stringResource(R.string.keyboard_card_title),
                style = Bauspiel.Typography.label.textStyle(),
                color = palette.ink,
                modifier = Modifier.weight(1f),
            )
            DismissMark(stringResource(R.string.action_close), onDismiss)
        }
        Text(
            text = stringResource(R.string.keyboard_card_body),
            style = Bauspiel.Typography.note.balancedStyle(),
            color = palette.secondary,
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

/** The width of the longest ordinary time and length of a dictation: there all lines of the list begin. */
@Composable
private fun lineEdge(): Dp {
    val context = LocalContext.current
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    val style = Bauspiel.Typography.meta.textStyle()
    return remember(context, density, style, android.text.format.DateFormat.is24HourFormat(context)) {
        val widest = listOf(10, 22).maxOf { hour ->
            val time = LocalDate.now().atTime(hour, 58).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
            measurer.measure(Wording.takeMeta(context, Take(createdAtMs = time, durationSec = 600.0)), style).size.width
        }
        with(density) { widest.toDp() }
    }
}

/** The passage a search found, with the found words on ink. */
private fun foundWords(hit: SearchHit, palette: BauspielPalette): AnnotatedString = buildAnnotatedString {
    append(hit.snippet)
    hit.matches.forEach { (from, to) ->
        addStyle(SpanStyle(color = palette.onInk, background = palette.ink), from, to)
    }
}

/** What became of a dictation, with its sign. */
@Composable
private fun State(
    text: String,
    modifier: Modifier = Modifier,
    color: Color = BauspielPaletteCurrent.ink,
    sign: (@Composable () -> Unit)? = null,
) = Row(
    modifier = modifier,
    verticalAlignment = Alignment.CenterVertically,
    horizontalArrangement = Arrangement.spacedBy(8.dp),
) {
    sign?.invoke()
    Text(text = text, style = Bauspiel.Typography.smallLabel.textStyle(), color = color)
}

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
private fun TakeRow(
    take: Take,
    sound: () -> File?,
    lineEdge: Dp,
    isCovered: Boolean,
    /** With "Never" it is here only to be tried again, or in case Voice Lock was wrong. */
    goesWithTheApp: Boolean,
    progress: Float?,
    draft: String?,
    justKept: Boolean,
    /** It was made a moment ago, and nothing was said since. */
    isNew: Boolean,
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
    val hasLine = take.audioFileName != null && take.state == TakeState.WRITTEN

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
            // What became of it stands under the time where there is no room beside it.
            FlowRow(
                itemVerticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                // While a dictation is written, everything already stands where it will stand beside its line.
                val hasRoom = hasLine || take.audioFileName != null && take.state == TakeState.WRITING
                val onItsLine = if (hasRoom) Modifier.alignByBaseline() else Modifier
                Text(
                    text = meta,
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.secondary,
                    modifier = onItsLine
                        .paddingFromBaseline(top = if (hasRoom) LINE_ROOM else Dp.Unspecified)
                        .widthIn(min = if (hasLine) lineEdge else Dp.Unspecified),
                )
                if (hasLine) TakeLine(take, sound, isNew, Modifier.weight(1f).alignBy { it.measuredHeight })
                if (take.voiceLockSuppressed) State(labelResource(R.string.history_another_voice), onItsLine, palette.secondary)
                when (take.state) {
                    TakeState.WRITTEN -> if (justKept) {
                        State(labelResource(R.string.state_kept), onItsLine) { SignView(BauspielSign.DONE, size = 14.dp) }
                    }
                    TakeState.WRITING -> State(
                        WritingLine.percent(progress)
                            ?.let { labelResource(R.string.state_writing_progress, it) }
                            ?: labelResource(R.string.state_writing),
                        onItsLine,
                    ) { WritingDots(dotSize = 4.dp) }
                    TakeState.SILENT -> State(labelResource(R.string.state_nothing_heard), color = palette.secondary)
                    TakeState.FAILED -> State(labelResource(R.string.state_not_written)) {
                        SignView(BauspielSign.NEEDS_YOU, size = 14.dp)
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
                                    .background(palette.wellHi, CircleShape),
                            )
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(secondFraction)
                                    .height(10.dp)
                                    .background(palette.wellHi, CircleShape),
                            )
                        }
                    } else {
                        Text(
                            text = hit?.let { foundWords(it, palette) } ?: AnnotatedString(take.text.take(PREVIEW)),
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
                            text = draft.take(PREVIEW),
                            style = Bauspiel.Typography.wordsSmall.contentStyle(),
                            color = palette.secondary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
                TakeState.SILENT -> Unit
                TakeState.FAILED -> {
                    Spacer(Modifier.height(8.dp))
                    Beside(
                        gap = 12.dp,
                        modifier = Modifier.fillMaxWidth(),
                        words = {
                            Text(
                                text = stringResource(Wording.failure(take.failure)),
                                style = Bauspiel.Typography.note.textStyle(),
                                color = palette.secondary,
                            )
                        },
                    ) {
                        if (take.audioFileName != null) {
                            SoftButton(text = stringResource(R.string.action_try_again), onClick = onRetry)
                        }
                    }
                }
            }
            if (goesWithTheApp) {
                Text(
                    text = stringResource(R.string.history_until_closed),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.secondary,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }
        }

        Menu(expanded = menuExpanded, onDismiss = { menuExpanded = false }) {
            if (take.hasWords && !isCovered) {
                DropdownMenuItem(
                    text = { Text(stringResource(R.string.action_copy), style = Bauspiel.Typography.body.textStyle(), color = palette.ink) },
                    leadingIcon = {
                        Icon(painterResource(R.drawable.bs_il_copy), null, tint = palette.ink, modifier = Modifier.size(Bauspiel.Size.icon))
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
                    Icon(painterResource(R.drawable.bs_il_delete), null, tint = palette.danger, modifier = Modifier.size(Bauspiel.Size.icon))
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
