package com.waiwai.openramble.ui.screens

import android.content.Intent
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.OrdinaryWords
import com.waiwai.openramble.model.ShapeRecipe
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TapWordFixer
import com.waiwai.openramble.model.TextFlow
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.model.WordsSize
import com.waiwai.openramble.system.AudioPlayer
import com.waiwai.openramble.ui.components.DangerButton
import com.waiwai.openramble.ui.components.BauspielSwitch
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.floatingGlass
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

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
    onContinueTake: (String) -> Unit = {},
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
    val activity = LocalActivity.current
    DisposableEffect(takeId) {
        // Turning the phone redraws the page and does not close it.
        onDispose { if (activity?.isChangingConfigurations != true) dictation.closeTakePage(takeId) }
    }

    if (take == null) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .fillMaxSize()
                .background(palette.page),
        ) {
            Text(
                labelResource(R.string.take_deleted),
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.grey,
            )
        }
        return
    }

    var reviewed by remember(take.id, take.voiceLockSuppressed) { mutableStateOf(false) }
    if (take.voiceLockSuppressed && !reviewed) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(18.dp, Alignment.CenterVertically),
            modifier = Modifier.fillMaxSize().background(palette.page).padding(24.dp),
        ) {
            Text(stringResource(R.string.history_another_voice),
                style = Bauspiel.Typography.title.textStyle(), color = palette.ink)
            QuietButton(text = stringResource(R.string.history_show_text), onClick = { reviewed = true })
            QuietButton(text = stringResource(R.string.action_back), onClick = onBack)
        }
        return
    }

    var editing by rememberSaveable(take.id) { mutableStateOf(false) }
    var draftText by rememberSaveable(take.id) { mutableStateOf(take.text) }
    var confirmDelete by rememberSaveable(take.id) { mutableStateOf(false) }
    var moreOpen by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    var selectedRecipeKey by rememberSaveable(take.id) { mutableStateOf(ShapeRecipe.ORIGINAL.key) }
    var selectedWordIndex by remember(take.id) { mutableStateOf<Int?>(null) }
    var wordFixInput by remember(take.id) { mutableStateOf("") }

    val selectedRecipe = ShapeRecipe.fromKey(selectedRecipeKey)
    val shapedText = remember(take.text, take.rawVerbatimText, selectedRecipe) {
        selectedRecipe.of(take.cleanVerbatimText())
    }

    LaunchedEffect(take.text, editing) {
        if (!editing) draftText = take.text
    }

    // Auto-save edits 600 ms after typing pauses
    LaunchedEffect(draftText, editing) {
        if (editing && draftText != take.text) {
            delay(600L)
            dictation.store.update(take.id) { it.copy(text = draftText, rawVerbatimText = draftText) }
        }
    }

    val audioFile = remember(take.audioFileName) { dictation.store.audioFileFor(take) }

    val wordRole = when (WordsSize.forText(shapedText)) {
        WordsSize.LARGE -> Bauspiel.Typography.wordsLarge
        WordsSize.MEDIUM -> Bauspiel.Typography.words
        WordsSize.SMALL -> Bauspiel.Typography.wordsSmall
    }

    fun activeCopyOrShareText(): String = if (editing) draftText else shapedText

    fun shareText() {
        val out = activeCopyOrShareText()
        if (out.isBlank()) return
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, out)
        }
        context.startActivity(Intent.createChooser(intent, context.getString(R.string.take_share_text)))
    }

    fun shareAudio() {
        val file = audioFile ?: return
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "audio/wav"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(intent, context.getString(R.string.take_share_audio)))
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            // The bars at the bottom too: the word fix is typed there.
            .imePadding(),
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // Top bar: Back + metadata + Edit/Done
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            ) {
                IconBlock(
                    iconRes = R.drawable.bs_il_back,
                    contentDesc = stringResource(R.string.action_back),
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
                    val segSuffix =
                        if (take.segmentCount > 1) " · ${stringResource(R.string.take_parts, take.segmentCount)}" else ""
                    Text(
                        text = Wording.takeMeta(context, take) + segSuffix,
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.grey,
                    )
                }
                if (take.hasWords) {
                    if (editing) {
                        InkButton(
                            text = stringResource(R.string.action_done),
                            onClick = {
                                dictation.store.update(take.id) { it.copy(text = draftText, rawVerbatimText = draftText) }
                                editing = false
                            },
                        )
                    } else {
                        IconBlock(
                            iconRes = R.drawable.bs_il_edit,
                            contentDesc = stringResource(R.string.action_edit),
                            onClick = {
                                selectedWordIndex = null
                                editing = true
                            },
                        )
                    }
                }
            }

            // What can be done with the words, said in words.
            if (take.hasWords && !editing) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 6.dp),
                ) {
                    SoftButton(
                        text = stringResource(R.string.action_continue),
                        onClick = {
                            player.stop()
                            onContinueTake(take.id)
                        },
                    )
                    ShapeMenu(
                        selected = selectedRecipe,
                        onSelect = { recipe ->
                            selectedRecipeKey = recipe.key
                            if (recipe != ShapeRecipe.ORIGINAL) selectedWordIndex = null
                        },
                    )
                }
            }

            // Words body (capped at 680 dp readable width; clears floating glass toolbar)
            Box(
                contentAlignment = Alignment.TopCenter,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
            ) {
                Column(
                    modifier = Modifier
                        .widthIn(max = 680.dp)
                        .fillMaxWidth()
                        .padding(
                            start = 24.dp,
                            end = 24.dp,
                            top = 16.dp,
                            bottom = if (editing) 24.dp else 112.dp,
                        ),
                ) {
            when {
                take.state == TakeState.WRITING -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        WritingDots(dotSize = 6.dp)
                        Text(
                            text = labelResource(R.string.state_writing_now),
                            style = Bauspiel.Typography.smallLabel.textStyle(),
                            color = palette.ink,
                        )
                    }
                }
                editing -> {
                    BasicTextField(
                        value = draftText,
                        onValueChange = { draftText = it },
                        textStyle = wordRole.contentStyle().copy(color = palette.ink),
                        cursorBrush = SolidColor(palette.ink),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                take.state == TakeState.WRITTEN && selectedRecipe != ShapeRecipe.ORIGINAL -> {
                    Text(
                        text = shapedText,
                        style = wordRole.contentStyle(),
                        color = palette.ink,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(14.dp))
                    Text(
                        text = stringResource(R.string.shape_note),
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.grey,
                    )
                }
                take.state == TakeState.WRITTEN && take.words.isNotEmpty() && audioFile != null -> {
                    // Word-synced view + #16 Instant Tap-Word Fix: tap any word to hear ~0.6s padded slice & fix in 1 field.
                    val isActivePlayback = playback.isPlaying || playback.positionSec > 0.0
                    val wordsDirection = remember(take.text) {
                        if (TextFlow.isRightToLeft(take.text)) LayoutDirection.Rtl else LayoutDirection.Ltr
                    }
                    CompositionLocalProvider(LocalLayoutDirection provides wordsDirection) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            take.words.forEachIndexed { idx, w ->
                                val spoken = !isActivePlayback || playback.positionSec >= w.startSec
                                val isCurrent = (isActivePlayback &&
                                    playback.positionSec >= w.startSec &&
                                    playback.positionSec <= w.endSec + 0.15) || selectedWordIndex == idx
                                Text(
                                    text = w.text,
                                    style = wordRole.contentStyle(),
                                    color = if (spoken) palette.ink else palette.grey,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(Bauspiel.Radius.block))
                                        .background(if (isCurrent) palette.soft2 else Color.Transparent)
                                        .clickable {
                                            val (sliceStart, sliceEnd) = TapWordFixer.computeSliceWindow(w, take.durationSec)
                                            player.playSlice(audioFile, sliceStart, sliceEnd)
                                            selectedWordIndex = idx
                                            val (_, core, _) = TapWordFixer.splitPunctuation(w.text)
                                            wordFixInput = core.ifEmpty { w.text }
                                        }
                                        .padding(horizontal = 2.dp),
                                )
                            }
                        }
                    }
                    Spacer(Modifier.height(16.dp))
                    Text(
                        text = stringResource(R.string.take_tap_word_hint),
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.grey,
                    )
                    if (take.flags.isNotEmpty()) {
                        Spacer(Modifier.height(14.dp))
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .horizontalScroll(rememberScrollState()),
                        ) {
                            take.flags.forEach { flag ->
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(palette.dangerTint)
                                        .clickable { player.playFrom(audioFile, flag.offsetMs / 1000.0) }
                                        .padding(horizontal = 12.dp, vertical = 6.dp),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(6.dp)
                                            .background(palette.live, CircleShape),
                                    )
                                    Text(
                                        text = "${flag.timestampLabel()} ${flag.cleanLabel ?: stringResource(R.string.moment_flag)}",
                                        style = Bauspiel.Typography.meta.textStyle(),
                                        color = palette.live,
                                    )
                                }
                            }
                        }
                    }
                }
                take.state == TakeState.WRITTEN -> {
                    Text(
                        text = take.text,
                        style = wordRole.contentStyle(),
                        color = palette.ink,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                take.state == TakeState.SILENT -> {
                    Text(
                        text = labelResource(R.string.take_nothing_heard),
                        style = Bauspiel.Typography.heading.textStyle(),
                        color = palette.grey,
                    )
                }
                take.state == TakeState.FAILED -> {
                    Text(
                        text = stringResource(Wording.failure(take.failure)),
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                    Spacer(Modifier.height(12.dp))
                    SoftButton(
                        text = stringResource(R.string.action_try_again),
                        onClick = { dictation.rewriteTake(take.id) },
                    )
                }
            }
                }
            }
        }

        // Floating glass bottom toolbar: Tap-Word Fix bar + Scrubber (with red flag markers) + Play · Copy · Share · More
        if (!editing) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 14.dp),
            ) {
                val activeWordIdx = selectedWordIndex
                val activeWord = activeWordIdx?.let { take.words.getOrNull(it) }
                if (activeWord != null && audioFile != null) {
                    // A rule for an ordinary word would rewrite it in every later dictation too.
                    var always by remember(take.id, activeWordIdx) {
                        mutableStateOf(!OrdinaryWords.contains(TapWordFixer.splitPunctuation(activeWord.text).second))
                    }
                    Column(
                        modifier = Modifier
                            .widthIn(max = 560.dp)
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(18.dp))
                            .background(palette.card)
                            .border(1.dp, palette.divider, RoundedCornerShape(18.dp))
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            IconBlock(
                                iconRes = R.drawable.bs_il_play,
                                contentDesc = stringResource(R.string.action_play),
                                onClick = {
                                    val (s, e) = TapWordFixer.computeSliceWindow(activeWord, take.durationSec)
                                    player.playSlice(audioFile, s, e)
                                },
                            )
                            FieldBlock(
                                value = wordFixInput,
                                onValueChange = { wordFixInput = it },
                                placeholder = activeWord.text,
                                modifier = Modifier.weight(1f),
                            )
                            InkButton(
                                text = stringResource(R.string.action_save),
                                onClick = {
                                    dictation.fixTakeWord(take.id, activeWordIdx, wordFixInput, always)
                                    selectedWordIndex = null
                                },
                            )
                            IconBlock(
                                iconRes = R.drawable.bs_il_close,
                                contentDesc = stringResource(R.string.action_cancel),
                                onClick = { selectedWordIndex = null },
                            )
                        }
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .toggleable(value = always, role = Role.Switch) { always = it }
                                .padding(horizontal = 4.dp, vertical = 8.dp),
                        ) {
                            Text(
                                text = stringResource(R.string.word_fix_always),
                                style = Bauspiel.Typography.body.textStyle(),
                                color = palette.ink,
                                modifier = Modifier.weight(1f),
                            )
                            BauspielSwitch(checked = always)
                        }
                    }
                }

                if (audioFile != null && (playback.isPlaying || playback.positionSec > 0.0 || take.flags.isNotEmpty())) {
                    val total = (if (playback.durationSec > 0.0) playback.durationSec else take.durationSec)
                        .coerceAtLeast(0.1)
                    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .widthIn(max = 520.dp)
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(palette.soft)
                                .padding(horizontal = 14.dp, vertical = 6.dp),
                        ) {
                            BauspielScrubber(
                                fraction = (playback.positionSec / total).toFloat().coerceIn(0f, 1f),
                                flagFractions = take.flags.map { ((it.offsetMs / 1000.0) / total).toFloat().coerceIn(0f, 1f) },
                                onSeek = { frac -> player.seekTo(audioFile, frac * total) },
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                text = TimeFormatting.duration(playback.positionSec),
                                style = Bauspiel.Typography.meta.textStyle(),
                                color = palette.grey,
                            )
                        }
                    }
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .height(64.dp)
                        .floatingGlass(shape = CircleShape)
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                ) {
                        if (audioFile != null) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(48.dp)
                                    .clip(CircleShape)
                                    .clickable(role = Role.Button) { player.toggle(audioFile) },
                            ) {
                                Icon(
                                    painter = painterResource(
                                        if (playback.isPlaying) R.drawable.bs_il_pause else R.drawable.bs_il_play,
                                    ),
                                    contentDescription = stringResource(
                                        if (playback.isPlaying) R.string.action_pause else R.string.action_play,
                                    ),
                                    tint = palette.ink,
                                    modifier = Modifier.size(22.dp),
                                )
                            }
                        }

                        if (take.hasWords) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier
                                    .height(48.dp)
                                    .clip(CircleShape)
                                    .background(palette.ink)
                                    .clickable(role = Role.Button) {
                                        if (selectedRecipe == ShapeRecipe.ORIGINAL) {
                                            dictation.copyTake(take)
                                        } else {
                                            dictation.copyText(shapedText)
                                        }
                                        copied = true
                                        scope.launch {
                                            delay(Bauspiel.Motion.Ms.copiedHold.toLong())
                                            copied = false
                                        }
                                    }
                                    .padding(horizontal = 20.dp),
                            ) {
                                Icon(
                                    painter = painterResource(
                                        if (copied) R.drawable.bs_ic_check else R.drawable.bs_il_copy,
                                    ),
                                    contentDescription = null,
                                    tint = palette.onInk,
                                    modifier = Modifier.size(18.dp),
                                )
                                Text(
                                    text = stringResource(if (copied) R.string.action_copied else R.string.action_copy),
                                    style = Bauspiel.Typography.label.textStyle(),
                                    color = palette.onInk,
                                )
                            }

                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(48.dp)
                                    .clip(CircleShape)
                                    .clickable(role = Role.Button) { shareText() },
                            ) {
                                Icon(
                                    painter = painterResource(R.drawable.bs_il_share),
                                    contentDescription = stringResource(R.string.action_share),
                                    tint = palette.ink,
                                    modifier = Modifier.size(22.dp),
                                )
                            }
                        }

                        Box {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(48.dp)
                                    .clip(CircleShape)
                                    .clickable(role = Role.Button) { moreOpen = true },
                            ) {
                                Icon(
                                    painter = painterResource(R.drawable.bs_il_more),
                                    contentDescription = stringResource(R.string.action_more),
                                    tint = palette.ink,
                                    modifier = Modifier.size(22.dp),
                                )
                            }
                            DropdownMenu(
                                expanded = moreOpen,
                                onDismissRequest = { moreOpen = false },
                                containerColor = palette.card,
                            ) {
                                if (audioFile != null) {
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                text = stringResource(R.string.take_write_again),
                                                style = Bauspiel.Typography.body.textStyle(),
                                                color = palette.ink,
                                            )
                                        },
                                        onClick = {
                                            moreOpen = false
                                            dictation.rewriteTake(take.id)
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                text = stringResource(R.string.take_share_audio),
                                                style = Bauspiel.Typography.body.textStyle(),
                                                color = palette.ink,
                                            )
                                        },
                                        onClick = {
                                            moreOpen = false
                                            shareAudio()
                                        },
                                    )
                                }
                                DropdownMenuItem(
                                    text = {
                                        Text(
                                            text = stringResource(R.string.action_delete),
                                            style = Bauspiel.Typography.body.textStyle(),
                                            color = palette.danger,
                                        )
                                    },
                                    onClick = {
                                        moreOpen = false
                                        confirmDelete = true
                                    },
                                )
                            }
                        }
                }
            }
        }
    }

    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            containerColor = palette.card,
            title = {
                Text(
                    labelResource(R.string.take_delete_title),
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                Text(
                    stringResource(R.string.take_delete_body),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.grey,
                )
            },
            confirmButton = {
                DangerButton(
                    text = stringResource(R.string.action_delete),
                    onClick = {
                        confirmDelete = false
                        player.stop()
                        dictation.store.delete(take.id)
                        onBack()
                    },
                )
            },
            dismissButton = {
                QuietButton(text = stringResource(R.string.action_cancel), onClick = { confirmDelete = false })
            },
        )
    }
}

/** One button for every form the words can take. It carries the name of the form they are in. */
@Composable
private fun ShapeMenu(selected: ShapeRecipe, onSelect: (ShapeRecipe) -> Unit) {
    val palette = BauspielPaletteCurrent
    var open by remember { mutableStateOf(false) }
    Box {
        SoftButton(
            text = stringResource(
                if (selected == ShapeRecipe.ORIGINAL) R.string.shape_title else Wording.shapeRecipe(selected),
            ),
            onClick = { open = true },
        )
        DropdownMenu(
            expanded = open,
            onDismissRequest = { open = false },
            shape = RoundedCornerShape(Bauspiel.Radius.pane),
            containerColor = palette.card,
        ) {
            ShapeRecipe.entries.forEach { recipe ->
                DropdownMenuItem(
                    text = {
                        Text(
                            text = stringResource(Wording.shapeRecipe(recipe)),
                            style = Bauspiel.Typography.body.textStyle(),
                            color = palette.ink,
                        )
                    },
                    trailingIcon = {
                        if (recipe == selected) {
                            Icon(
                                painter = painterResource(R.drawable.bs_ic_check),
                                contentDescription = null,
                                tint = palette.ink,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    },
                    onClick = {
                        open = false
                        onSelect(recipe)
                    },
                )
            }
        }
    }
}

@Composable
private fun BauspielScrubber(
    fraction: Float,
    flagFractions: List<Float> = emptyList(),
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
        // #21 Red Moment Flag markers placed accurately along the timeline.
        flagFractions.forEach { flagFrac ->
            val markerX = with(density) { ((widthPx - 6f).coerceAtLeast(0f) * flagFrac.coerceIn(0f, 1f)).toDp() }
            Box(
                modifier = Modifier
                    .padding(start = markerX)
                    .size(width = 4.dp, height = 16.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(palette.live),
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
