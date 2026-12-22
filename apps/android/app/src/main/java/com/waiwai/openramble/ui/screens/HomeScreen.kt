package com.waiwai.openramble.ui.screens

import android.content.Intent
import android.provider.Settings
import android.text.format.DateUtils
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import com.waiwai.openramble.model.KeyboardState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.LocalRambleRecall
import com.waiwai.openramble.model.SettingsState
import com.waiwai.openramble.model.StageContent
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeGrouping
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.VoiceLockProfile
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.model.WritingLine
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.CircleActionButton
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.floatingGlass
import com.waiwai.openramble.ui.components.rememberGlassAccessibility
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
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
import kotlin.math.max
import kotlin.math.roundToInt

enum class HomeTab {
    DICTATE,
    HISTORY,
}

@Composable
fun HomeScreen(
    dictation: DictationController,
    activeTab: HomeTab = HomeTab.DICTATE,
    onSelectTab: (HomeTab) -> Unit = {},
    onToggleRecord: () -> Unit,
    onOpenTake: (String) -> Unit,
    onOpenTakeAt: (String, Double?) -> Unit = { id, _ -> onOpenTake(id) },
    onOpenAudioFile: () -> Unit,
    onOpenGuide: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenVoiceLockTeaching: () -> Unit,
    onOpenMicPermission: () -> Unit,
    onOpenWalkMode: () -> Unit = {},
    onOpenStats: () -> Unit = {},
) {
    val palette = BauspielPaletteCurrent
    val ui by dictation.ui.collectAsState()
    val takes by dictation.store.takes.collectAsState()
    val settingsState by dictation.settings.state.collectAsState()
    val voiceLockProfile by dictation.voiceLockProfile.collectAsState()
    val voiceLockProfiles by dictation.voiceLockProfiles.collectAsState()
    val ghostActive by dictation.ghostMode.isActive.collectAsState()

    var showCoveredText by rememberSaveable { mutableStateOf(false) }
    var searching by rememberSaveable { mutableStateOf(false) }
    var askMode by rememberSaveable { mutableStateOf(false) }
    var flaggedOnly by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }

    // Leaving History re-covers text; leaving Dictate clears any Stage result.
    LaunchedEffect(activeTab) {
        if (activeTab != HomeTab.HISTORY) {
            showCoveredText = false
            searching = false
            query = ""
        }
        if (activeTab != HomeTab.DICTATE) {
            dictation.clearStageResult()
        }
    }
    LaunchedEffect(ui.isRecording) {
        if (ui.isRecording && activeTab != HomeTab.DICTATE) {
            onSelectTab(HomeTab.DICTATE)
        }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_PAUSE) {
        showCoveredText = false
        searching = false
        query = ""
        // #2 Infinite Pause: keep paused takes alive across screen lock / background.
        dictation.clearStageResult()
    }

    // Keep unused callbacks referenced cleanly without cluttering the Stage.
    val openGuide = onOpenGuide
    val openMic = onOpenMicPermission

    val a11y = rememberGlassAccessibility()
    val stageBg = palette.tone
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(if (activeTab == HomeTab.DICTATE) stageBg else palette.page),
    ) {
        if (activeTab == HomeTab.DICTATE && !a11y.reduceMotion && !a11y.increaseContrast && !a11y.reduceTransparency) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.radialGradient(
                            colors = listOf(
                                palette.aura.copy(alpha = if (ui.isRecording) 0.28f else 0.18f),
                                Color.Transparent,
                            ),
                            center = Offset(540f, 1950f),
                            radius = 960f,
                        ),
                    ),
            )
        }

        when (activeTab) {
            HomeTab.DICTATE -> StagePane(
                dictation = dictation,
                ui = ui,
                takes = takes,
                settingsState = settingsState,
                ghostActive = ghostActive,
                voiceLockProfile = voiceLockProfile,
                voiceLockProfiles = voiceLockProfiles,
                onToggleRecord = onToggleRecord,
                onOpenTake = onOpenTake,
                onOpenSettings = onOpenSettings,
                onOpenVoiceLockTeaching = onOpenVoiceLockTeaching,
                onOpenWalkMode = onOpenWalkMode,
            )
            HomeTab.HISTORY -> HistoryPane(
                dictation = dictation,
                ui = ui,
                takes = takes,
                settingsState = settingsState,
                showCoveredText = !settingsState.coverHistoryText,
                onToggleCover = { dictation.settings.setCoverHistoryText(!settingsState.coverHistoryText) },
                searching = searching,
                askMode = askMode,
                flaggedOnly = flaggedOnly,
                query = query,
                onToggleSearch = {
                    searching = !searching
                    if (!searching) {
                        query = ""
                        askMode = false
                    }
                },
                onToggleAskMode = { askMode = !askMode },
                onToggleFlaggedOnly = { flaggedOnly = !flaggedOnly },
                onQueryChange = { query = it },
                onOpenTake = onOpenTake,
                onOpenTakeAt = onOpenTakeAt,
                onOpenAudioFile = onOpenAudioFile,
                onOpenStats = onOpenStats,
            )
        }

        if (!ui.isRecording) {
            HomeBottomBar(
                activeTab = activeTab,
                onSelectTab = onSelectTab,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(bottom = 18.dp),
            )
        }
    }
    @Suppress("UNUSED_EXPRESSION")
    openGuide
    @Suppress("UNUSED_EXPRESSION")
    openMic
}

@Composable
private fun StagePane(
    dictation: DictationController,
    ui: DictationUiState,
    takes: List<Take>,
    settingsState: SettingsState,
    ghostActive: Boolean,
    voiceLockProfile: VoiceLockProfile?,
    voiceLockProfiles: Map<String, VoiceLockProfile>,
    onToggleRecord: () -> Unit,
    onOpenTake: (String) -> Unit,
    onOpenSettings: () -> Unit,
    onOpenVoiceLockTeaching: () -> Unit,
    onOpenWalkMode: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    var revealsSuppressed by remember(ui.stageResult?.id) { mutableStateOf(false) }
    var keyboardState by remember { mutableStateOf(readKeyboardState(context)) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        keyboardState = readKeyboardState(context)
    }

    val activeMicProfile = dictation.voiceLock.profileForDevice(dictation.activeInputDeviceUid) ?: voiceLockProfile
    val hasOtherMicOnly = dictation.voiceLock.profileForDevice(dictation.activeInputDeviceUid) == null && voiceLockProfiles.isNotEmpty()
    val voiceLockActive = settingsState.voiceLockEnabled &&
        dictation.voiceLockModelReady &&
        !hasOtherMicOnly &&
        activeMicProfile?.isReady == true

    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 20.dp)
            .padding(bottom = 90.dp),
    ) {
        // Top bar: Voice Lock chip + Settings (or timer + Following your voice while recording)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 12.dp),
        ) {
            if (ui.isRecording) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .floatingGlass(CircleShape)
                        .padding(horizontal = 14.dp, vertical = 8.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(8.dp)
                            .background(if (ui.paused) palette.secondary else palette.live, CircleShape),
                    )
                    Text(
                        text = TimeFormatting.duration(ui.elapsedSec),
                        style = Bauspiel.Typography.timer.textStyle(),
                        color = palette.ink,
                    )
                }
                Spacer(Modifier.weight(1f))
                // #21 Drop Moment Flag button during active recording.
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(if (ui.activeFlags.isNotEmpty()) palette.live else palette.soft)
                        .clickable(role = Role.Button) { dictation.dropMomentFlag() }
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                ) {
                    Text(
                        text = stringResource(R.string.moment_flag) + if (ui.activeFlags.isEmpty()) "" else " (${ui.activeFlags.size})",
                        style = Bauspiel.Typography.smallLabel.textStyle(),
                        color = if (ui.activeFlags.isNotEmpty()) Color.White else palette.ink,
                    )
                }
                if (voiceLockActive && !ui.paused) {
                    Spacer(Modifier.width(8.dp))
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .floatingGlass(CircleShape)
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    ) {
                        Icon(
                            painter = painterResource(R.drawable.bs_ic_voice_lock),
                            contentDescription = null,
                            tint = palette.live,
                            modifier = Modifier.size(18.dp),
                        )
                        Text(
                            text = stringResource(R.string.stage_following_voice),
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.ink,
                        )
                    }
                }
            } else {
                val chipLabel = when {
                    voiceLockActive -> stringResource(R.string.stage_voice_lock_on)
                    hasOtherMicOnly && !settingsState.voiceLockEnabled -> stringResource(R.string.settings_voice_lock_teach)
                    settingsState.voiceLockEnabled && dictation.voiceLockModelReady ->
                        stringResource(R.string.stage_voice_lock_learning)
                    else -> stringResource(R.string.stage_voice_lock_off)
                }
                CircleActionButton(
                    iconRes = if (settingsState.voiceLockEnabled) R.drawable.bs_ic_voice_lock else R.drawable.bs_ic_voice_lock_open,
                    contentDesc = chipLabel,
                    diameter = 48.dp, floating = true,
                    onClick = {
                        when {
                            settingsState.voiceLockEnabled -> dictation.settings.setVoiceLockEnabled(false)
                            dictation.voiceLockModelReady && !hasOtherMicOnly && activeMicProfile?.isReady == true ->
                                dictation.settings.setVoiceLockEnabled(true)
                            else -> onOpenVoiceLockTeaching()
                        }
                    },
                )
                Spacer(Modifier.width(8.dp))
                // #23 1-tap Ghost Mode toggle: nothing dictated while it is on is saved.
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .height(40.dp)
                        .clip(CircleShape)
                        .background(if (ghostActive) palette.ink else palette.soft)
                        .toggleable(value = ghostActive, role = Role.Switch) { dictation.ghostMode.setActive(it) }
                        .padding(horizontal = 12.dp),
                ) {
                    Text(
                        text = stringResource(R.string.ghost_name),
                        style = Bauspiel.Typography.smallLabel.textStyle(),
                        color = if (ghostActive) palette.onInk else palette.ink,
                    )
                }
                Spacer(Modifier.width(6.dp))
                // #21 Eyes-free OLED Pocket Walk Mode launch pill.
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .height(40.dp)
                        .clip(CircleShape)
                        .background(palette.soft)
                        .clickable(role = Role.Button) { onOpenWalkMode() }
                        .padding(horizontal = 12.dp),
                ) {
                    Text(
                        text = stringResource(R.string.walk_title),
                        style = Bauspiel.Typography.smallLabel.textStyle(),
                        color = palette.ink,
                    )
                }
                Spacer(Modifier.weight(1f))
                CircleActionButton(
                    iconRes = if (settingsState.coverHistoryText) R.drawable.bs_il_eye else R.drawable.bs_il_eye_off,
                    contentDesc = stringResource(if (settingsState.coverHistoryText) R.string.history_show_text else R.string.history_cover_text),
                    diameter = 48.dp, floating = true,
                    onClick = { dictation.settings.setCoverHistoryText(!settingsState.coverHistoryText) },
                )
                Spacer(Modifier.width(8.dp))
                CircleActionButton(
                    iconRes = R.drawable.bs_il_settings,
                    contentDesc = stringResource(R.string.settings_title),
                    diameter = 48.dp,
                    floating = true,
                    onClick = onOpenSettings,
                )
            }
        }

        // Center Stage content
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
        ) {
            val showsHistory = takes.isNotEmpty() &&
                settingsState.keepDictations != com.waiwai.openramble.model.KeepDictations.NEVER
            when (StageContent.of(ui, showsHistory, settingsState.coverHistoryText)) {
                StageContent.PAUSED -> {
                    Text(stringResource(R.string.action_continue), style = Bauspiel.Typography.display.textStyle(),
                        color = palette.secondary, modifier = Modifier.align(Alignment.Center))
                }
                StageContent.LISTENING -> {
                    LiveListeningStage(
                        heights = ui.skylineHeights,
                        liveDraft = if (settingsState.showWordsWhileTalking && !settingsState.coverHistoryText) ui.liveDraft else "",
                        modifier = Modifier.fillMaxSize(),
                    )
                }
                StageContent.GHOST -> {
                    GhostResults(
                        ui = ui,
                        coversText = settingsState.coverHistoryText,
                        notesVoiceLeftOut = settingsState.notifyWhenVoiceLeftOut,
                        onCopy = dictation::copyTake,
                        onClose = dictation::dismissGhostResult,
                    )
                }
                StageContent.HISTORY -> {
                    LazyColumn(modifier = Modifier.fillMaxSize(), contentPadding = PaddingValues(vertical = 20.dp)) {
                        item {
                            Text(stringResource(R.string.history_title), style = Bauspiel.Typography.display.textStyle(),
                                color = palette.ink, modifier = Modifier.padding(bottom = 12.dp))
                        }
                        items(takes, key = { it.id }) { take ->
                            TakeRow(take, settingsState.coverHistoryText || take.voiceLockSuppressed,
                                ui.progressByTakeId[take.id], ui.draftsByTakeId[take.id], ui.recentlyKeptTakeId == take.id,
                                { onOpenTake(take.id) }, { dictation.copyTake(take) },
                                { dictation.deleteTake(take.id) }, { dictation.rewriteTake(take.id) })
                        }
                    }
                }
                StageContent.RESULT -> ui.stageResult?.let { result ->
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
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                SoftButton(
                                    text = stringResource(R.string.stage_show_anyway),
                                    onClick = { revealsSuppressed = true },
                                )
                            }
                        } else {
                            Text(
                                text = result.text,
                                style = Bauspiel.Typography.words.contentStyle(),
                                color = palette.ink,
                                modifier = Modifier.fillMaxWidth(),
                            )
                            val secs = max(1, result.durationSec.roundToInt())
                            Text(
                                text = stringResource(
                                    if (settingsState.autoCopy) R.string.stage_copied_seconds else R.string.stage_done_seconds,
                                    secs,
                                ),
                                style = Bauspiel.Typography.meta.textStyle(),
                                color = palette.grey,
                            )
                            if (settingsState.notifyWhenVoiceLeftOut && result.voiceLockPartialFiltered) {
                                Text(
                                    text = stringResource(R.string.stage_voice_lock_partial),
                                    style = Bauspiel.Typography.note.textStyle(),
                                    color = palette.grey,
                                )
                            }
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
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
                StageContent.WRITING -> {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        WritingDots()
                        Text(
                            text = stringResource(R.string.state_writing_now),
                            style = Bauspiel.Typography.display.textStyle(),
                            color = palette.secondary,
                        )
                    }
                }
                StageContent.EMPTY -> {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.stage_headline),
                            style = Bauspiel.Typography.display.textStyle(),
                            color = palette.secondary,
                            textAlign = TextAlign.Center,
                        )
                        if (takes.isNotEmpty() && keyboardState == KeyboardState.OFF && !settingsState.keyboardCardDismissed) {
                            Row(
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(16.dp))
                                    .background(palette.card)
                                    .border(1.dp, palette.divider, RoundedCornerShape(16.dp))
                                    .padding(14.dp),
                            ) {
                                Column(
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                    modifier = Modifier.weight(1f),
                                ) {
                                    Text(
                                        text = stringResource(R.string.keyboard_card_title),
                                        style = Bauspiel.Typography.label.textStyle(),
                                        color = palette.ink,
                                    )
                                    Text(
                                        text = stringResource(R.string.keyboard_card_body),
                                        style = Bauspiel.Typography.note.textStyle(),
                                        color = palette.grey,
                                    )
                                }
                                Column(
                                    horizontalAlignment = Alignment.End,
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Icon(
                                        painter = painterResource(R.drawable.bs_ic_close_16),
                                        contentDescription = stringResource(R.string.action_cancel),
                                        tint = palette.grey,
                                        modifier = Modifier
                                            .size(20.dp)
                                            .clickable { dictation.settings.dismissKeyboardCard() },
                                    )
                                    SoftButton(
                                        text = stringResource(R.string.keyboard_card_action),
                                        onClick = {
                                            context.startActivity(
                                                Intent(Settings.ACTION_INPUT_METHOD_SETTINGS).apply {
                                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                                },
                                            )
                                        },
                                    )
                                }
                            }
                        }
                        if (takes.isNotEmpty() && !settingsState.historyMigrationNoteDismissed) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier
                                    .background(palette.soft, CircleShape)
                                    .padding(start = 14.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
                            ) {
                                Text(
                                    text = stringResource(R.string.stage_migration_note),
                                    style = Bauspiel.Typography.note.textStyle(),
                                    color = palette.grey,
                                )
                                Icon(
                                    painter = painterResource(R.drawable.bs_ic_close_16),
                                    contentDescription = stringResource(R.string.action_cancel),
                                    tint = palette.grey,
                                    modifier = Modifier
                                        .size(20.dp)
                                        .clickable { dictation.settings.dismissHistoryMigrationNote() },
                                )
                            }
                        }
                    }
                }
            }
        }

        // Keep the gesture node mounted as the microphone opens and closes.
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                if (ui.isRecording) CircleActionButton(
                    iconRes = R.drawable.bs_il_delete, contentDesc = stringResource(R.string.action_discard),
                    diameter = 52.dp, floating = true, onClick = dictation::discardRecording)
            }
            RecordBlock(recording = ui.isRecording && !ui.paused,
                onClick = { if (ui.paused) dictation.resumeRecording() else onToggleRecord() },
                onHoldRelease = dictation::pauseRecording)
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                if (ui.isRecording) CircleActionButton(
                    iconRes = if (ui.paused) R.drawable.bs_il_check else R.drawable.bs_il_pause,
                    contentDesc = stringResource(if (ui.paused) R.string.action_done else R.string.action_pause),
                    diameter = 52.dp, floating = true,
                    onClick = { if (ui.paused) dictation.stopAndTranscribe() else dictation.pauseRecording() })
            }
        }
        Text(
            text = when {
                ui.paused || (!ui.isRecording && takes.isEmpty()) -> ""
                ui.isRecording -> stringResource(R.string.stage_tap_to_finish)
                else -> stringResource(R.string.ime_tap_to_speak)
            },
            modifier = Modifier.align(Alignment.CenterHorizontally).padding(top = 10.dp),
            style = Bauspiel.Typography.note.textStyle(),
            color = palette.secondary,
        )
    }
}

/** Ghost takes until each is closed. They are nowhere else, so nothing but a closed card removes one. */
@Composable
private fun GhostResults(
    ui: DictationUiState,
    coversText: Boolean,
    notesVoiceLeftOut: Boolean,
    onCopy: (Take) -> Unit,
    onClose: (String) -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(vertical = 20.dp),
        verticalArrangement = Arrangement.spacedBy(28.dp),
    ) {
        item {
            Text(stringResource(R.string.ghost_name), style = Bauspiel.Typography.display.textStyle(), color = palette.ink)
            Text(
                text = stringResource(R.string.ghost_result_note),
                style = Bauspiel.Typography.note.textStyle(),
                color = palette.grey,
                modifier = Modifier.padding(top = 4.dp),
            )
        }
        if (ui.ghostWritingIds.isNotEmpty()) {
            item {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    WritingDots()
                    Text(
                        text = stringResource(R.string.state_writing_now),
                        style = Bauspiel.Typography.heading.textStyle(),
                        color = palette.secondary,
                    )
                }
            }
        }
        items(ui.ghostResults, key = { it.id }) { take ->
            var revealed by remember(take.id, coversText) { mutableStateOf(false) }
            val covered = (coversText || take.voiceLockSuppressed) && !revealed
            Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.fillMaxWidth()) {
                if (covered) {
                    Text(
                        text = stringResource(
                            if (take.voiceLockSuppressed) R.string.notice_voice_lock_ignored else R.string.history_covered_label,
                        ),
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                } else {
                    Text(
                        text = take.text,
                        style = Bauspiel.Typography.words.contentStyle(),
                        color = palette.ink,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    if (notesVoiceLeftOut && take.voiceLockPartialFiltered) {
                        Text(
                            text = stringResource(R.string.stage_voice_lock_partial),
                            style = Bauspiel.Typography.note.textStyle(),
                            color = palette.grey,
                        )
                    }
                }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (covered) {
                        SoftButton(
                            text = stringResource(
                                if (take.voiceLockSuppressed) R.string.stage_show_anyway else R.string.history_show_text,
                            ),
                            onClick = { revealed = true },
                        )
                    }
                    if (!covered || !take.voiceLockSuppressed) {
                        InkButton(text = stringResource(R.string.action_copy), onClick = { onCopy(take) })
                        CircleActionButton(
                            iconRes = R.drawable.bs_il_share,
                            contentDesc = stringResource(R.string.action_share),
                            diameter = 44.dp,
                            onClick = {
                                val share = Intent(Intent.ACTION_SEND).apply {
                                    type = "text/plain"
                                    putExtra(Intent.EXTRA_TEXT, take.text)
                                }
                                runCatching { context.startActivity(Intent.createChooser(share, null)) }
                            },
                        )
                    }
                    CircleActionButton(
                        iconRes = R.drawable.bs_il_close,
                        contentDesc = stringResource(R.string.action_close),
                        diameter = 44.dp,
                        onClick = { onClose(take.id) },
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HistoryPane(
    dictation: DictationController,
    ui: DictationUiState,
    takes: List<Take>,
    settingsState: SettingsState,
    showCoveredText: Boolean,
    onToggleCover: () -> Unit,
    searching: Boolean,
    askMode: Boolean,
    flaggedOnly: Boolean,
    query: String,
    onToggleSearch: () -> Unit,
    onToggleAskMode: () -> Unit,
    onToggleFlaggedOnly: () -> Unit,
    onQueryChange: (String) -> Unit,
    onOpenTake: (String) -> Unit,
    onOpenTakeAt: (String, Double?) -> Unit,
    onOpenAudioFile: () -> Unit,
    onOpenStats: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current

    val anyFlagged = remember(takes) { takes.any { !it.voiceLockSuppressed && it.flags.isNotEmpty() } }
    val recallResponse = remember(takes, query, searching, askMode) {
        if (searching && askMode && query.isNotBlank()) {
            LocalRambleRecall.ask(takes, query, limit = 5)
        } else {
            null
        }
    }
    val filtered = remember(takes, query, searching, askMode, flaggedOnly) {
        var list = if (flaggedOnly) TakeGrouping.filterFlagged(takes) else takes
        if (searching && !askMode && query.isNotBlank()) {
            list = TakeGrouping.filter(list, query)
        }
        list
    }
    val groups = remember(filtered) { TakeGrouping.groupByDay(filtered) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding(),
    ) {
        // Header: the title, then the filter, the statistics and the buttons,
        // which take a line of their own where the words are too long for one.
        FlowRow(
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 12.dp),
        ) {
            Text(
                text = labelResource(R.string.history_title),
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                maxLines = 1,
                modifier = Modifier
                    .weight(1f)
                    .align(Alignment.CenterVertically)
                    .padding(end = 8.dp),
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .weight(1f, fill = false)
                        .horizontalScroll(rememberScrollState()),
                ) {
                    if (anyFlagged) {
                        Box(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(if (flaggedOnly) palette.live else palette.soft)
                                .clickable(role = Role.Checkbox) { onToggleFlaggedOnly() }
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        ) {
                            Text(
                                text = stringResource(R.string.history_flagged),
                                style = Bauspiel.Typography.smallLabel.textStyle(),
                                color = if (flaggedOnly) Color.White else palette.ink,
                            )
                        }
                    }
                    Box(
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(palette.soft)
                            .clickable(role = Role.Button) { onOpenStats() }
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.stats_title),
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.ink,
                        )
                    }
                }
                if (settingsState.coverHistoryText && takes.isNotEmpty()) {
                    IconBlock(
                        iconRes = if (showCoveredText) R.drawable.bs_il_eye_off else R.drawable.bs_il_eye,
                        contentDesc = stringResource(if (showCoveredText) R.string.history_cover_text else R.string.history_show_text),
                        onClick = onToggleCover,
                    )
                }
                IconBlock(
                    iconRes = R.drawable.bs_il_search,
                    contentDesc = stringResource(R.string.action_search),
                    onClick = onToggleSearch,
                )
                IconBlock(
                    iconRes = R.drawable.bs_il_folder,
                    contentDesc = stringResource(R.string.home_menu_open_file),
                    onClick = onOpenAudioFile,
                )
            }
        }

        if (searching) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 4.dp),
            ) {
                // #22 "Ask" local semantic recall toggle right inside the search bar.
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .height(44.dp)
                        .clip(CircleShape)
                        .background(if (askMode) palette.ink else palette.soft)
                        .clickable(role = Role.Switch) { onToggleAskMode() }
                        .padding(horizontal = 14.dp),
                ) {
                    Text(
                        text = stringResource(R.string.recall_ask),
                        style = Bauspiel.Typography.smallLabel.textStyle(),
                        color = if (askMode) palette.onInk else palette.ink,
                    )
                }
                FieldBlock(
                    value = query,
                    onValueChange = onQueryChange,
                    placeholder = stringResource(
                        if (askMode) R.string.recall_placeholder else R.string.home_search_placeholder,
                    ),
                    modifier = Modifier.weight(1f),
                )
                IconBlock(
                    iconRes = R.drawable.bs_il_close,
                    contentDesc = stringResource(R.string.home_close_search),
                    onClick = onToggleSearch,
                )
            }
            if (recallResponse != null) {
                Column(
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp, vertical = 8.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(palette.soft)
                        .padding(14.dp),
                ) {
                    if (recallResponse.citations.isEmpty()) {
                        Text(
                            text = stringResource(R.string.home_no_matches),
                            style = Bauspiel.Typography.note.textStyle(),
                            color = palette.grey,
                        )
                    } else {
                        Text(
                            text = recallResponse.answer,
                            style = Bauspiel.Typography.body.contentStyle(),
                            color = palette.ink,
                        )
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            recallResponse.citations.forEach { citation ->
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(palette.page)
                                        .clickable {
                                            onOpenTakeAt(citation.documentId, citation.t0Ms / 1000.0)
                                        }
                                        .padding(horizontal = 10.dp, vertical = 8.dp),
                                ) {
                                    Text(
                                        text = citation.timestampLabel,
                                        style = Bauspiel.Typography.smallLabel.textStyle(),
                                        color = palette.live,
                                    )
                                    Text(
                                        text = citation.snippet,
                                        style = Bauspiel.Typography.note.contentStyle(),
                                        color = palette.ink,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f),
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        when {
            takes.isEmpty() -> {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 32.dp),
                ) {
                    Text(
                        text = labelResource(R.string.history_empty_title),
                        style = Bauspiel.Typography.heading.textStyle(),
                        color = palette.ink,
                        textAlign = TextAlign.Center,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = stringResource(R.string.history_empty_body),
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                        textAlign = TextAlign.Center,
                    )
                }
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
            else -> {
                val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
                LazyColumn(
                    contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 4.dp, bottom = 112.dp + navBottom),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    if (settingsState.coverHistoryText && !showCoveredText && !settingsState.historyCoverNoteDismissed) {
                        item(key = "cover-note") {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(bottom = 8.dp)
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
                            val isCovered = take.voiceLockSuppressed ||
                                (settingsState.coverHistoryText && !showCoveredText)
                            TakeRow(
                                take = take,
                                isCovered = isCovered,
                                progress = ui.progressByTakeId[take.id],
                                draft = ui.draftsByTakeId[take.id],
                                justKept = ui.recentlyKeptTakeId == take.id,
                                onOpen = { onOpenTake(take.id) },
                                onCopy = { dictation.copyTake(take) },
                                onDelete = { dictation.deleteTake(take.id) },
                                onRetry = { dictation.rewriteTake(take.id) },
                            )
                            HorizontalDivider(thickness = 1.dp, color = palette.divider)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HomeBottomBar(
    activeTab: HomeTab,
    onSelectTab: (HomeTab) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .floatingGlass(CircleShape)
            .padding(horizontal = 10.dp, vertical = 8.dp),
    ) {
        BottomTabItem(
            selected = activeTab == HomeTab.DICTATE,
            iconRes = if (activeTab == HomeTab.DICTATE) R.drawable.bs_ic_microphone else R.drawable.bs_il_microphone,
            label = stringResource(R.string.nav_dictate),
            onClick = { onSelectTab(HomeTab.DICTATE) },
        )
        BottomTabItem(
            selected = activeTab == HomeTab.HISTORY,
            iconRes = if (activeTab == HomeTab.HISTORY) R.drawable.bs_ic_history else R.drawable.bs_il_history,
            label = stringResource(R.string.nav_history),
            onClick = { onSelectTab(HomeTab.HISTORY) },
        )
    }
}

@Composable
private fun BottomTabItem(
    selected: Boolean,
    iconRes: Int,
    label: String,
    onClick: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .defaultMinSize(minHeight = 44.dp)
            .clip(CircleShape)
            .background(if (selected) palette.glassPress else Color.Transparent)
            .clickable(role = Role.Tab, onClick = onClick)
            .semantics { this.selected = selected }
            .padding(horizontal = 18.dp, vertical = 10.dp),
    ) {
        Icon(
            painter = painterResource(iconRes),
            contentDescription = null,
            tint = if (selected) palette.ink else palette.grey,
            modifier = Modifier.size(18.dp),
        )
        Text(
            text = label,
            style = Bauspiel.Typography.labelCompact.textStyle(),
            color = if (selected) palette.ink else palette.grey,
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
        modifier = modifier.padding(horizontal = 8.dp),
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
                            text = take.text,
                            style = Bauspiel.Typography.wordsSmall.contentStyle(),
                            color = palette.ink,
                            maxLines = 2,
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
