package com.waiwai.openramble.ui.screens

import android.animation.ValueAnimator
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.annotation.StringRes
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.ReedField
import com.waiwai.openramble.model.SettingsState
import com.waiwai.openramble.model.StageContent
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TextFlow
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.ui.components.AnyText
import com.waiwai.openramble.ui.components.CircleActionButton
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.FittingText
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.RecordBlock
import com.waiwai.openramble.ui.components.Reeds
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.endsAtEdge
import com.waiwai.openramble.ui.components.floatingGlass
import com.waiwai.openramble.ui.components.pageEdge
import com.waiwai.openramble.ui.components.rememberGlassAccessibility
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withTimeoutOrNull

/** Marks are worth making once a recording is long enough to look for a place in it. */
private const val FLAGS_FROM_SEC = 60.0

/** Room the record button takes at the bottom of the page. */
private val DOCK_HEIGHT = 164.dp

/** How much of the stage the reeds have. Words stand above them, in the sky. */
private const val FIELD_SHARE = 0.62f

/** The whole app on one page: what was said above, the record button below. */
@Composable
fun HomeScreen(
    dictation: DictationController,
    onToggleRecord: () -> Unit,
    onOpenTake: (String) -> Unit,
    onOpenAudioFile: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenVoiceLockTeaching: () -> Unit,
    onOpenWalkMode: () -> Unit,
    totalWords: Long,
    onOpenStats: () -> Unit,
    /** Ctrl+F was pressed, here or on another page. */
    asksForSearch: Boolean = false,
    onSearchOpened: () -> Unit = {},
) {
    val palette = BauspielPaletteCurrent
    val ui by dictation.ui.collectAsState()
    val takes by dictation.store.takes.collectAsState()
    val settingsState by dictation.settings.state.collectAsState()

    // Read here so that a voice learned meanwhile shows at once.
    val voices by dictation.keptVoices.collectAsState()
    val knowsVoice = voices.isKnown && dictation.voiceLockModelReady

    // Covered text is shown only while the person looks at it.
    var peeking by rememberSaveable { mutableStateOf(false) }
    var searching by rememberSaveable { mutableStateOf(false) }
    var flaggedOnly by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    val covers = settingsState.coverHistoryText && !peeking
    val listState = rememberLazyListState()
    val searchFocus = remember { FocusRequester() }

    fun closeSearch() {
        searching = false
        query = ""
    }
    LaunchedEffect(asksForSearch) {
        if (!asksForSearch) return@LaunchedEffect
        if (searching) searchFocus.requestFocus() else searching = true
        onSearchOpened()
    }
    LaunchedEffect(ui.isRecording) {
        if (ui.isRecording) closeSearch()
    }
    // What was just said is at the top.
    LaunchedEffect(takes.firstOrNull()?.id) { if (!searching) listState.scrollToItem(0) }
    LifecycleEventEffect(Lifecycle.Event.ON_PAUSE) {
        peeking = false
        closeSearch()
        dictation.clearStageResult()
    }
    BackHandler(enabled = searching) { closeSearch() }

    Box(modifier = Modifier.fillMaxSize().background(palette.tone)) {
        Aura(listening = ui.isRecording)
        Column(modifier = Modifier.fillMaxSize().statusBarsPadding()) {
            when {
                ui.isRecording -> ListeningBar(dictation, ui, onlyMe = settingsState.voiceLockEnabled && knowsVoice, onOpenWalkMode)
                searching -> SearchBar(query, onQueryChange = { query = it }, searchFocus, onClose = ::closeSearch)
                else -> HomeBar(
                    dictation = dictation,
                    onlyMe = settingsState.voiceLockEnabled && knowsVoice,
                    knowsVoice = knowsVoice,
                    canPeek = settingsState.coverHistoryText && takes.isNotEmpty(),
                    peeking = peeking,
                    onPeek = { peeking = !peeking },
                    onOpenSettings = onOpenSettings,
                    onOpenVoiceLockTeaching = onOpenVoiceLockTeaching,
                )
            }
            val content = StageContent.of(
                ui = ui,
                keeps = settingsState.keepDictations != KeepDictations.NEVER,
                hasTakes = takes.isNotEmpty(),
                coversText = covers,
            )
            val shown = when {
                liesDown(dictation, ui) -> StageContent.WRITING
                // With "Never" the last words stand on the page, and a search has to show the list instead.
                searching && !ui.isRecording -> StageContent.HISTORY
                else -> content
            }
            Crossfade(shown == StageContent.HISTORY, Modifier.weight(1f), tween(Bauspiel.Motion.Ms.move), "page") { isList ->
                if (isList) {
                    HistoryList(
                        dictation = dictation,
                        ui = ui,
                        takes = takes,
                        covers = covers,
                        searching = searching,
                        query = if (searching) query else "",
                        flaggedOnly = flaggedOnly,
                        onToggleFlaggedOnly = { flaggedOnly = !flaggedOnly },
                        onOpenTake = onOpenTake,
                        totalWords = totalWords,
                        onOpenStats = onOpenStats,
                        state = listState,
                        bottomRoom = if (searching) 24.dp else DOCK_HEIGHT,
                        modifier = Modifier.fillMaxSize().imePadding(),
                    )
                } else {
                    Stage(shown, dictation, ui, settingsState, onOpenTake)
                }
            }
        }
        if (!searching || ui.isRecording) {
            Dock(
                dictation = dictation,
                ui = ui,
                canSearch = takes.isNotEmpty(),
                onToggleRecord = onToggleRecord,
                onSearch = { searching = true },
                onOpenAudioFile = onOpenAudioFile,
                modifier = Modifier.align(Alignment.BottomCenter),
            )
        }
    }
}

/**
 * True for the moment after a recording in which its reeds lie down as lines
 * of writing. Words that are ready sooner end it sooner.
 */
@Composable
private fun liesDown(dictation: DictationController, ui: DictationUiState): Boolean {
    val wasRecording = remember { booleanArrayOf(false) }
    var lying by remember(ui.isRecording) { mutableStateOf(wasRecording[0] && !ui.isRecording) }
    LaunchedEffect(ui.isRecording) {
        wasRecording[0] = ui.isRecording
        if (!lying) return@LaunchedEffect
        // A deleted recording is not written.
        delay(120)
        if (dictation.ui.value.isTranscribing && ValueAnimator.areAnimatorsEnabled()) {
            delay(400)
            withTimeoutOrNull(400) { dictation.ui.first { !it.isTranscribing } }
        }
        lying = false
    }
    return lying
}

@Composable
private fun Aura(listening: Boolean) {
    val palette = BauspielPaletteCurrent
    val a11y = rememberGlassAccessibility()
    if (a11y.reduceMotion || a11y.increaseContrast || a11y.reduceTransparency) return
    // It comes from the record button, on every size of screen.
    Box(
        modifier = Modifier
            .fillMaxSize()
            .drawBehind {
                drawRect(
                    Brush.radialGradient(
                        colors = listOf(palette.aura.copy(alpha = if (listening) 0.28f else 0.18f), Color.Transparent),
                        center = Offset(size.width / 2, size.height - 120.dp.toPx()),
                        radius = 366.dp.toPx(),
                    ),
                )
            },
    )
}

/** Whose words are written, and the settings. */
@Composable
private fun HomeBar(
    dictation: DictationController,
    onlyMe: Boolean,
    knowsVoice: Boolean,
    canPeek: Boolean,
    peeking: Boolean,
    onPeek: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenVoiceLockTeaching: () -> Unit,
) {
    val voiceLockName = stringResource(R.string.settings_voice_lock)
    BarRow {
        Box(Modifier.weight(1f).padding(end = 8.dp)) {
            StagePill(
                onClick = {
                    if (knowsVoice) dictation.settings.setVoiceLockEnabled(!onlyMe) else onOpenVoiceLockTeaching()
                },
                modifier = Modifier.semantics { contentDescription = voiceLockName },
            ) {
                WhoIsHeard(onlyMe)
            }
        }
        if (canPeek) {
            CircleActionButton(
                iconRes = if (peeking) R.drawable.bs_il_eye_off else R.drawable.bs_il_eye,
                contentDesc = stringResource(if (peeking) R.string.history_cover_text else R.string.history_show_text),
                diameter = 48.dp,
                floating = true,
                onClick = onPeek,
            )
            Spacer(Modifier.width(8.dp))
        }
        CircleActionButton(
            iconRes = R.drawable.bs_il_settings,
            contentDesc = stringResource(R.string.settings_title),
            diameter = 48.dp,
            floating = true,
            onClick = onOpenSettings,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ListeningBar(
    dictation: DictationController,
    ui: DictationUiState,
    onlyMe: Boolean,
    onOpenWalkMode: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val sound = dictation.sound.collectAsState()
    val isLong by remember { derivedStateOf { sound.value.elapsedSec >= FLAGS_FROM_SEC } }
    BarRow {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .height(48.dp)
                .floatingGlass(CircleShape)
                .padding(horizontal = 16.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(8.dp)
                    .background(if (ui.paused) palette.secondary else palette.live, CircleShape),
            )
            RecordedTime(dictation)
            if (onlyMe) WhoIsHeard(onlyMe = true)
        }
        // Beside each other where there is room, else one under the other.
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.weight(1f).padding(start = 8.dp),
        ) {
            // A short dictation needs no marks in it.
            if (isLong || ui.activeFlags.isNotEmpty()) {
                val flags = ui.activeFlags.size
                StagePill(onClick = { dictation.dropMomentFlag() }) {
                    PillText(stringResource(R.string.moment_flag) + if (flags == 0) "" else " ($flags)")
                }
            }
            StagePill(onClick = onOpenWalkMode) { PillText(stringResource(R.string.walk_title)) }
        }
    }
}

/** How long the recording is, in whole seconds. Only this is written again when the next one begins. */
@Composable
internal fun RecordedTime(dictation: DictationController, before: String = "", color: Color = BauspielPaletteCurrent.ink) {
    val sound = dictation.sound.collectAsState()
    val time by remember { derivedStateOf { TimeFormatting.shownSeconds(sound.value.elapsedSec) } }
    Text(
        text = before + TimeFormatting.duration(time),
        style = Bauspiel.Typography.timer.textStyle(),
        color = color,
    )
}

@Composable
private fun SearchBar(query: String, onQueryChange: (String) -> Unit, focus: FocusRequester, onClose: () -> Unit) {
    LaunchedEffect(Unit) { focus.requestFocus() }
    BarRow {
        FieldBlock(
            value = query,
            onValueChange = onQueryChange,
            placeholder = stringResource(R.string.home_search_placeholder),
            modifier = Modifier.weight(1f).focusRequester(focus),
        )
        Spacer(Modifier.width(8.dp))
        IconBlock(
            iconRes = R.drawable.bs_il_close,
            contentDesc = stringResource(R.string.home_close_search),
            onClick = onClose,
            modifier = Modifier.endsAtEdge(),
        )
    }
}

@Composable
private fun BarRow(content: @Composable RowScope.() -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = pageEdge(), end = pageEdge(), top = 12.dp, bottom = 8.dp)
            .heightIn(min = 48.dp),
        content = content,
    )
}

/** Whose words are written down, said in words: the lock by itself does not say it. */
@Composable
private fun WhoIsHeard(onlyMe: Boolean) {
    val palette = BauspielPaletteCurrent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(
            painter = painterResource(if (onlyMe) R.drawable.bs_ic_voice_lock else R.drawable.bs_ic_voice_lock_open),
            contentDescription = null,
            tint = palette.ink,
            modifier = Modifier.size(Bauspiel.Size.icon),
        )
        PillText(stringResource(if (onlyMe) R.string.stage_only_me else R.string.stage_everyone))
    }
}

/** The one shape of what floats at the top of the page. */
@Composable
private fun StagePill(onClick: () -> Unit, modifier: Modifier = Modifier, content: @Composable () -> Unit) = Box(
    contentAlignment = Alignment.Center,
    modifier = Modifier
        .height(48.dp)
        .floatingGlass(CircleShape)
        .clip(CircleShape)
        .clickable(role = Role.Button, onClick = onClick)
        .then(modifier)
        .padding(horizontal = 16.dp),
) { content() }

@Composable
private fun PillText(text: String) = FittingText(
    text = text,
    style = Bauspiel.Typography.smallLabel.textStyle(),
    color = BauspielPaletteCurrent.ink,
)

/** What stands above the record button when it is not the list: words, and below them the reeds. */
@Composable
private fun Stage(
    content: StageContent,
    dictation: DictationController,
    ui: DictationUiState,
    settingsState: SettingsState,
    onOpenTake: (String) -> Unit,
) {
    val isOpen by remember(dictation) { dictation.sound.map { it.isOpen }.distinctUntilChanged() }.collectAsState(false)
    val phase = when (content) {
        // The sun is up only while the microphone hears.
        StageContent.LISTENING -> if (isOpen) ReedField.Phase.LISTENING else ReedField.Phase.PAUSED
        StageContent.PAUSED -> ReedField.Phase.PAUSED
        StageContent.WRITING -> ReedField.Phase.WRITING
        else -> ReedField.Phase.RESTING
    }
    Box(modifier = Modifier.fillMaxSize().navigationBarsPadding()) {
        Reeds(
            phase = phase,
            level = { dictation.sound.value.level },
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(bottom = DOCK_HEIGHT - 44.dp)
                .fillMaxWidth()
                .fillMaxHeight(FIELD_SHARE),
        )
        val hasField = phase != ReedField.Phase.RESTING
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(if (hasField) 1 - FIELD_SHARE else 1f)
                .padding(start = pageEdge(), end = pageEdge(), bottom = if (hasField) 0.dp else DOCK_HEIGHT),
        ) {
            when (content) {
                StageContent.HISTORY -> Unit
                StageContent.EMPTY -> StageLine(R.string.stage_headline)
                StageContent.PAUSED -> StageLine(R.string.state_paused)
                StageContent.WRITING -> StageLine(R.string.state_writing_now)
                StageContent.LISTENING -> {
                    val shows = settingsState.showWordsWhileTalking && !settingsState.coverHistoryText
                    if (shows && ui.liveDraft.isNotBlank()) LiveWords(ui.liveDraft) else StageLine(R.string.state_listening)
                }
                StageContent.RESULT -> ui.stageResult?.let {
                    StageResult(it, dictation, settingsState, copied = ui.lastCopiedTakeId == it.id, onOpenTake = onOpenTake)
                }
            }
        }
    }
}

@Composable
private fun StageLine(@StringRes text: Int) = WholeWords(
    text = stringResource(text),
    style = Bauspiel.Typography.display.textStyle(),
    color = BauspielPaletteCurrent.secondary,
    textAlign = TextAlign.Center,
    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
)

/** Lines. No screen shows as many above the reeds. */
private const val LIVE_LINES = 60

/**
 * The words as they are heard. The newest stay in sight, and older ones leave at the top. Those that left it long
 * ago are not laid out again with every phrase: they end where a line did, so the others stand as they stood.
 */
@Composable
private fun LiveWords(words: String) {
    var left by remember { mutableStateOf("") }
    val isCut = left.isNotEmpty() && words.startsWith(left)
    LiveLines(
        words = if (isCut) words.substring(left.length) else words,
        // The first letter of all of them says which way they run.
        style = Bauspiel.Typography.words.contentStyle().let {
            if (!isCut) it else it.copy(textDirection = if (TextFlow.isRightToLeft(words)) TextDirection.Rtl else TextDirection.Ltr)
        },
        onTextLayout = { lines ->
            if (lines.lineCount > LIVE_LINES * 2) {
                val gone = lines.getLineStart(lines.lineCount - LIVE_LINES)
                left = words.take((if (isCut) left.length else 0) + gone)
            }
        },
    )
}

@Composable
private fun LiveLines(words: String, style: TextStyle, onTextLayout: (TextLayoutResult) -> Unit) = Text(
    text = words,
    style = style,
    color = BauspielPaletteCurrent.ink,
    onTextLayout = onTextLayout,
    modifier = Modifier
        .fillMaxSize()
        .padding(bottom = 12.dp)
        .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
        .drawWithContent {
            drawContent()
            val fade = Brush.verticalGradient(0f to Color.Transparent, 1f to Color.Black, endY = 48.dp.toPx())
            drawRect(fade, blendMode = BlendMode.DstIn)
        }
        .clipToBounds()
        .wrapContentHeight(align = Alignment.Bottom, unbounded = true),
)

/** The words of a dictation that History does not keep. */
@Composable
private fun StageResult(
    result: Take,
    dictation: DictationController,
    settingsState: SettingsState,
    copied: Boolean,
    onOpenTake: (String) -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    var revealsSuppressed by remember(result.id) { mutableStateOf(false) }
    Column(
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState()),
    ) {
        if (result.voiceLockSuppressed && !revealsSuppressed) {
            Text(
                text = stringResource(R.string.notice_voice_lock_ignored),
                style = Bauspiel.Typography.body.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            if (settingsState.keepDictations == KeepDictations.NEVER) {
                Text(
                    text = stringResource(R.string.history_until_closed),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.grey,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.fillMaxWidth(),
            ) {
                SoftButton(
                    text = stringResource(R.string.history_show_text),
                    onClick = { revealsSuppressed = true },
                )
            }
        } else {
            AnyText(
                text = result.text,
                style = Bauspiel.Typography.words.contentStyle(),
                color = palette.ink,
                modifier = Modifier.fillMaxWidth(),
            )
            val secs = max(1, result.durationSec.roundToInt())
            Text(
                text = stringResource(
                    if (copied) R.string.stage_copied_seconds else R.string.stage_done_seconds,
                    secs,
                ),
                style = Bauspiel.Typography.note.textStyle(),
                color = palette.grey,
            )
            if (result.voiceLockPartialFiltered) {
                Text(
                    text = stringResource(R.string.stage_voice_lock_partial),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.grey,
                )
            }
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                InkButton(
                    text = stringResource(R.string.action_copy),
                    onClick = { dictation.copyTake(result) },
                )
                CircleActionButton(
                    iconRes = R.drawable.bs_il_share,
                    contentDesc = stringResource(R.string.action_share),
                    diameter = 44.dp,
                    onClick = {
                        val share = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, result.text)
                        }
                        runCatching { context.startActivity(Intent.createChooser(share, null)) }
                    },
                )
                if (dictation.store.take(result.id) != null) {
                    CircleActionButton(
                        iconRes = R.drawable.bs_il_more,
                        contentDesc = stringResource(R.string.action_more),
                        diameter = 44.dp,
                        onClick = { onOpenTake(result.id) },
                    )
                }
            }
        }
    }
}

/** The record button, and beside it what can be done now. */
@Composable
private fun Dock(
    dictation: DictationController,
    ui: DictationUiState,
    canSearch: Boolean,
    onToggleRecord: () -> Unit,
    onSearch: () -> Unit,
    onOpenAudioFile: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    val recordFocus = remember { FocusRequester() }
    // Enter or Space ends what Ctrl+N began. After a touch nothing takes the focus, so a finger sees no ring.
    LaunchedEffect(ui.isRecording) { if (ui.isRecording) recordFocus.requestFocus() }
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = modifier
            .fillMaxWidth()
            // The list fades out under the button.
            .background(Brush.verticalGradient(0f to palette.tone.copy(alpha = 0f), 0.3f to palette.tone))
            .navigationBarsPadding()
            .padding(start = pageEdge(), end = pageEdge(), top = 52.dp, bottom = 8.dp),
    ) {
        // The record button stays one and the same view as the microphone opens and closes.
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                when {
                    ui.isRecording -> CircleActionButton(
                        iconRes = R.drawable.bs_il_delete,
                        contentDesc = stringResource(R.string.action_discard),
                        diameter = 52.dp,
                        floating = true,
                        onClick = dictation::discardRecording,
                    )
                    canSearch -> CircleActionButton(
                        iconRes = R.drawable.bs_il_search,
                        contentDesc = stringResource(R.string.action_search),
                        diameter = 52.dp,
                        floating = true,
                        onClick = onSearch,
                    )
                }
            }
            RecordBlock(
                recording = ui.isRecording && !ui.paused,
                paused = ui.paused,
                onClick = { if (ui.paused) dictation.resumeRecording() else onToggleRecord() },
                onHoldRelease = dictation::pauseRecording,
                modifier = Modifier.focusRequester(recordFocus),
            )
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                when {
                    ui.paused -> CircleActionButton(
                        iconRes = R.drawable.bs_il_check,
                        contentDesc = stringResource(R.string.action_done),
                        diameter = 52.dp,
                        floating = true,
                        onClick = { dictation.stopAndTranscribe() },
                    )
                    ui.isRecording -> CircleActionButton(
                        iconRes = R.drawable.bs_il_pause,
                        contentDesc = stringResource(R.string.action_pause),
                        diameter = 52.dp,
                        floating = true,
                        onClick = { dictation.pauseRecording() },
                    )
                    else -> CircleActionButton(
                        iconRes = R.drawable.bs_il_folder,
                        contentDesc = stringResource(R.string.home_menu_open_file),
                        diameter = 52.dp,
                        floating = true,
                        onClick = onOpenAudioFile,
                    )
                }
            }
        }
        Text(
            text = if (ui.isRecording && !ui.paused) stringResource(R.string.stage_tap_to_finish) else "",
            modifier = Modifier.padding(top = 10.dp),
            style = Bauspiel.Typography.note.textStyle(),
            color = palette.secondary,
            textAlign = TextAlign.Center,
        )
    }
}
