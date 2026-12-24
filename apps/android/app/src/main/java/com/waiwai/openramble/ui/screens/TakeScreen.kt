package com.waiwai.openramble.ui.screens

import android.content.Intent
import androidx.activity.compose.LocalActivity
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.coerceAtLeast
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.Line
import com.waiwai.openramble.model.MomentFlag
import com.waiwai.openramble.model.OrdinaryWords
import com.waiwai.openramble.model.Reading
import com.waiwai.openramble.model.ShapeRecipe
import com.waiwai.openramble.model.Shortcut
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import com.waiwai.openramble.model.TapWordFixer
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.TimedWord
import com.waiwai.openramble.model.Winds
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.model.WordsSize
import com.waiwai.openramble.system.AudioPlayer
import com.waiwai.openramble.system.PlaybackState
import com.waiwai.openramble.ui.components.BauspielSwitch
import com.waiwai.openramble.ui.components.Beside
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.FittingText
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.LONG_TEXT
import com.waiwai.openramble.ui.components.Menu
import com.waiwai.openramble.ui.components.OnShortcut
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.PlayedLine
import com.waiwai.openramble.ui.components.ReadText
import com.waiwai.openramble.ui.components.ShapedText
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.ToCome
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.endsAtEdge
import com.waiwai.openramble.ui.components.floatingGlass
import com.waiwai.openramble.ui.components.heardSoFar
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.components.reedsAcross
import com.waiwai.openramble.ui.components.rememberWork
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.roundToInt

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

    val player = remember { AudioPlayer(context.applicationContext, scope) }
    // Only what shows the place in the sound reads it: it changes many times a second.
    val playback = player.state.collectAsState()
    val isPlaying by remember { derivedStateOf { playback.value.isPlaying } }
    val hasBegun by remember { derivedStateOf { playback.value.isPlaying || playback.value.positionSec > 0.0 } }

    DisposableEffect(Unit) {
        onDispose { player.stop() }
    }
    val activity = LocalActivity.current
    DisposableEffect(takeId) {
        // Turning the phone redraws the page and does not close it.
        onDispose { if (activity?.isChangingConfigurations != true) dictation.closeTakePage(takeId) }
    }

    if (take == null) {
        InPlaceOfWords(onBack) {
            Text(
                labelResource(R.string.take_deleted),
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.secondary,
            )
        }
        return
    }

    var reviewed by remember(take.id, take.voiceLockSuppressed) { mutableStateOf(false) }
    if (take.voiceLockSuppressed && !reviewed) {
        InPlaceOfWords(onBack) {
            Text(
                stringResource(R.string.history_another_voice),
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            SoftButton(text = stringResource(R.string.history_show_text), onClick = { reviewed = true })
        }
        return
    }

    var editing by rememberSaveable(take.id) { mutableStateOf(false) }
    // What is not being edited is the take's own text, which can be too long for what Android keeps for a page.
    var draftText by rememberSaveable(take.id, stateSaver = Saver<String, String>({ it.takeIf { editing } }, { it })) {
        mutableStateOf(take.text)
    }
    var moreOpen by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    var selectedRecipeKey by rememberSaveable(take.id) { mutableStateOf(ShapeRecipe.ORIGINAL.key) }
    // The word being heard and fixed, counted in the text as it is read.
    var selectedWordIndex by remember(take.id, take.text) { mutableStateOf<Int?>(null) }
    var wordFixInput by remember(take.id) { mutableStateOf("") }
    var listening by remember(take.id) { mutableStateOf(false) }
    var barsHeight by remember { mutableStateOf(0) }

    val selectedRecipe = ShapeRecipe.fromKey(selectedRecipeKey)
    val isShort = take.text.length <= LONG_TEXT
    /** The words in the shape that was picked. A long take has none for a moment. */
    val shapedText = if (selectedRecipe == ShapeRecipe.ORIGINAL) take.text else {
        rememberWork(isShort, take.text, take.rawVerbatimText, selectedRecipe) { selectedRecipe.of(take.cleanVerbatimText()) }
    }
    val reading = rememberWork(isShort, take.text, take.words) { Reading(take) }
    val shownWords = reading?.words.orEmpty()
    val timeline = reading?.timeline
    val heard = remember(timeline) { derivedStateOf { timeline?.at(playback.value.positionSec) } }

    LaunchedEffect(take.text, editing) {
        if (!editing) draftText = take.text
    }

    // A page left with nothing in it keeps the words it had: a dictation is deleted by Delete.
    val saveDraft by rememberUpdatedState {
        if (editing && draftText.isNotBlank() && draftText != take.text) {
            dictation.store.update(take.id) { it.withText(draftText) }
        }
    }

    // Edits are saved 600 ms after typing pauses, and whatever way the page is left.
    LaunchedEffect(draftText, editing) {
        delay(600L)
        saveDraft()
    }
    DisposableEffect(take.id) {
        onDispose { saveDraft() }
    }

    val audioFile = remember(take.audioFileName) { dictation.store.audioFileFor(take) }

    /** The word at [index] of the shown text, with the time it was said. */
    fun wordAt(index: Int): TimedWord? {
        val word = shownWords.getOrNull(index) ?: return null
        val times = timeline ?: return null
        return TimedWord(word.text, times.starts[index], times.ends[index])
    }

    fun playWord(word: TimedWord) {
        val (start, end) = TapWordFixer.computeSliceWindow(word, take.durationSec)
        audioFile?.let { player.playSlice(it, start, end) }
    }

    /** Listening goes on from the word that was fixed; one word heard by itself leaves nothing behind. */
    fun closeWord() {
        selectedWordIndex = null
        if (!listening) player.stop()
    }

    val wordRole = when (WordsSize.forText(shapedText ?: take.text)) {
        WordsSize.LARGE -> Bauspiel.Typography.wordsLarge
        WordsSize.MEDIUM -> Bauspiel.Typography.words
        WordsSize.SMALL -> Bauspiel.Typography.wordsSmall
    }

    /** A press that comes before the shape is there waits for it. */
    fun activeCopyOrShareText(): String =
        if (editing) draftText else shapedText ?: selectedRecipe.of(take.cleanVerbatimText())

    fun copyWords() {
        if (selectedRecipe == ShapeRecipe.ORIGINAL) dictation.copyTake(take) else dictation.copyText(activeCopyOrShareText())
        copied = true
        scope.launch {
            delay(Bauspiel.Motion.Ms.copiedHold.toLong())
            copied = false
        }
    }

    fun playOrPause() {
        val file = audioFile ?: return
        listening = true
        player.toggle(file)
    }

    // The keys press the buttons of the bar at the bottom. While the words are edited there is none.
    OnShortcut { asked ->
        when {
            editing -> false
            asked == Shortcut.COPY && take.hasWords -> { copyWords(); true }
            asked == Shortcut.PLAY && audioFile != null && selectedWordIndex == null -> { playOrPause(); true }
            else -> false
        }
    }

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
            .background(palette.sheet)
            .statusBarsPadding()
            .navigationBarsPadding()
            // The bars at the bottom too: the word fix is typed there.
            .imePadding(),
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // Top bar: Back + metadata + Edit/Done
            PageBar(
                onBack = onBack,
                trailing = {
                    if (editing) {
                        InkButton(
                            text = stringResource(R.string.action_done),
                            onClick = {
                                saveDraft()
                                editing = false
                            },
                        )
                    } else if (take.hasWords) {
                        IconBlock(
                            iconRes = R.drawable.bs_il_edit,
                            contentDesc = stringResource(R.string.action_edit),
                            onClick = {
                                player.stop()
                                listening = false
                                selectedWordIndex = null
                                editing = true
                            },
                            modifier = Modifier.endsAtEdge(),
                        )
                    }
                },
            ) {
                val segSuffix =
                    if (take.segmentCount > 1) " · ${stringResource(R.string.take_parts, take.segmentCount)}" else ""
                Text(
                    text = Wording.takeMeta(context, take) + segSuffix,
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.secondary,
                    modifier = Modifier.padding(end = 8.dp),
                )
            }

            // What can be done with the words, said in words.
            if (take.hasWords && !editing) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(horizontal = PAGE_EDGE, vertical = 8.dp),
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

            // The words. The page itself is no wider than a line reads well, and the glass bar stays clear of them.
            Box(
                contentAlignment = Alignment.TopCenter,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(
                            start = PAGE_EDGE,
                            end = PAGE_EDGE,
                            top = 16.dp,
                            // Clear of whatever stands on the page's end: the bar, the scrubber, a word being fixed.
                            bottom = if (editing) 24.dp else with(LocalDensity.current) { barsHeight.toDp() } + 24.dp,
                        ),
                ) {
            when {
                take.state == TakeState.WRITING -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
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
                    if (shapedText == null) ToCome() else ShapedText(text = shapedText, style = wordRole.contentStyle())
                    Spacer(Modifier.height(16.dp))
                    Text(
                        text = stringResource(R.string.shape_note),
                        style = Bauspiel.Typography.meta.textStyle(),
                        color = palette.secondary,
                    )
                }
                take.state == TakeState.WRITTEN -> {
                    val follows = listening && selectedWordIndex == null && hasBegun
                    val tappable = timeline != null && audioFile != null
                    ReadText(
                        text = take.text,
                        words = shownWords,
                        style = wordRole.contentStyle(),
                        heard = { if (follows) heard.value else null },
                        selected = selectedWordIndex,
                        room = with(LocalDensity.current) { barsHeight.toDp() },
                        onTap = if (!tappable) null else { index ->
                            wordAt(index)?.let { word ->
                                playWord(word)
                                selectedWordIndex = index
                                wordFixInput = TapWordFixer.splitPunctuation(word.text).second.ifEmpty { word.text }
                            }
                        },
                    )
                    if (tappable) {
                        Spacer(Modifier.height(16.dp))
                        Text(
                            text = stringResource(R.string.take_tap_word_hint),
                            style = Bauspiel.Typography.meta.textStyle(),
                            color = palette.secondary,
                        )
                    }
                    if (audioFile != null && take.flags.isNotEmpty()) {
                        MomentFlagRow(take.flags) { flag ->
                            listening = true
                            selectedWordIndex = null
                            player.playFrom(audioFile, flag.offsetMs / 1000.0)
                        }
                    }
                }
                take.state == TakeState.SILENT -> {
                    Text(
                        text = labelResource(R.string.take_nothing_heard),
                        style = Bauspiel.Typography.heading.textStyle(),
                        color = palette.secondary,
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

        // Floating at the bottom: the word being fixed, or where the sound is, and Play, Copy, Share, More.
        if (!editing) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .onSizeChanged { barsHeight = it.height }
                    .padding(horizontal = 12.dp, vertical = 12.dp),
            ) {
                val activeWordIdx = selectedWordIndex
                val activeWord = activeWordIdx?.let(::wordAt)
                if (activeWord != null && audioFile != null) {
                    // A rule for an ordinary word would rewrite it in every later dictation too.
                    var always by remember(take.id, activeWordIdx) {
                        mutableStateOf(!OrdinaryWords.contains(TapWordFixer.splitPunctuation(activeWord.text).second))
                    }
                    val save = {
                        dictation.fixTakeWord(take.id, activeWordIdx, wordFixInput, always)
                        closeWord()
                    }
                    Column(
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .padding(horizontal = PAGE_EDGE - 12.dp)
                            .widthIn(max = 520.dp)
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(Bauspiel.Radius.pane))
                            .background(palette.raised)
                            .border(1.dp, palette.hairline, RoundedCornerShape(Bauspiel.Radius.pane))
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            IconBlock(
                                iconRes = R.drawable.bs_il_play,
                                contentDesc = stringResource(R.string.action_play),
                                onClick = { playWord(activeWord) },
                            )
                            FieldBlock(
                                value = wordFixInput,
                                onValueChange = { wordFixInput = it },
                                placeholder = activeWord.text,
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                                keyboardActions = KeyboardActions(onDone = { save() }),
                                modifier = Modifier.weight(1f),
                            )
                            IconBlock(
                                iconRes = R.drawable.bs_il_close,
                                contentDesc = stringResource(R.string.action_cancel),
                                onClick = ::closeWord,
                            )
                        }
                        Beside(
                            gap = 12.dp,
                            words = {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                                    modifier = Modifier
                                        .heightIn(min = 48.dp)
                                        .toggleable(value = always, role = Role.Switch) { always = it }
                                        .padding(horizontal = 4.dp),
                                ) {
                                    Text(
                                        text = stringResource(R.string.word_fix_always),
                                        style = Bauspiel.Typography.body.textStyle(),
                                        color = palette.ink,
                                        modifier = Modifier.weight(1f),
                                    )
                                    BauspielSwitch(checked = always)
                                }
                            },
                            other = { InkButton(text = stringResource(R.string.action_save), onClick = save) },
                        )
                    }
                }

                if (activeWord != null) return@Column

                if (audioFile != null && (hasBegun || take.flags.isNotEmpty())) {
                    Playhead(playback, take, audioFile) { seconds ->
                        listening = true
                        player.seekTo(audioFile, seconds)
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
                                    .clickable(role = Role.Button, onClick = ::playOrPause),
                            ) {
                                Icon(
                                    painter = painterResource(
                                        if (isPlaying) R.drawable.bs_il_pause else R.drawable.bs_il_play,
                                    ),
                                    contentDescription = stringResource(
                                        if (isPlaying) R.string.action_pause else R.string.action_play,
                                    ),
                                    tint = palette.ink,
                                    modifier = Modifier.size(Bauspiel.Size.icon),
                                )
                            }
                        }

                        if (take.hasWords) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier
                                    // The buttons beside it keep their size on a narrow phone.
                                    .weight(1f, fill = false)
                                    .height(48.dp)
                                    .clip(CircleShape)
                                    .background(palette.ink)
                                    .clickable(role = Role.Button, onClick = ::copyWords)
                                    .padding(horizontal = 16.dp),
                            ) {
                                // In large text the word needs the room of its picture.
                                if (LocalDensity.current.fontScale < 1.5f) {
                                    Icon(
                                        painter = painterResource(
                                            if (copied) R.drawable.bs_il_check else R.drawable.bs_il_copy,
                                        ),
                                        contentDescription = null,
                                        tint = palette.onInk,
                                        modifier = Modifier.size(Bauspiel.Size.icon),
                                    )
                                }
                                // As wide as the longer of the two, so that nothing moves after the tap.
                                Box(contentAlignment = Alignment.Center) {
                                    for (done in listOf(false, true)) {
                                        FittingText(
                                            text = stringResource(if (done) R.string.action_copied else R.string.action_copy),
                                            style = Bauspiel.Typography.label.textStyle(),
                                            color = if (done == copied) palette.onInk else Color.Transparent,
                                            modifier = if (done == copied) Modifier else Modifier.clearAndSetSemantics {},
                                        )
                                    }
                                }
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
                                    modifier = Modifier.size(Bauspiel.Size.icon),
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
                                    modifier = Modifier.size(Bauspiel.Size.icon),
                                )
                            }
                            Menu(expanded = moreOpen, onDismiss = { moreOpen = false }) {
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
                                        dictation.deleteTake(take.id)
                                        onBack()
                                    },
                                )
                            }
                        }
                }
            }
        }
    }
}

/** The page of a dictation whose words are not on it. */
@Composable
private fun InPlaceOfWords(onBack: () -> Unit, content: @Composable () -> Unit) = Box(
    contentAlignment = Alignment.Center,
    modifier = Modifier
        .fillMaxSize()
        .background(BauspielPaletteCurrent.sheet)
        .statusBarsPadding()
        .navigationBarsPadding(),
) {
    PageBar(onBack, Modifier.align(Alignment.TopCenter)) {}
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = Modifier.padding(horizontal = PAGE_EDGE),
    ) { content() }
}

/** The moments flagged while recording. A tap plays from there. */
@Composable
private fun MomentFlagRow(flags: List<MomentFlag>, onPlay: (MomentFlag) -> Unit) {
    val palette = BauspielPaletteCurrent
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 8.dp)
            .horizontalScroll(rememberScrollState()),
    ) {
        for (flag in flags) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .clip(CircleShape)
                    .clickable(role = Role.Button) { onPlay(flag) },
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .background(palette.well, CircleShape)
                        .heightIn(min = Bauspiel.Size.iconBlock)
                        .padding(horizontal = 12.dp),
                ) {
                    // The mark it has on the line of the sound. Red is only for a microphone that is open.
                    Box(Modifier.size(width = 4.dp, height = 12.dp).background(palette.ink, CircleShape))
                    Text(
                        text = "${TimeFormatting.duration((flag.offsetMs / 1000).toDouble())} ${flag.cleanLabel ?: stringResource(R.string.moment_flag)}",
                        style = Bauspiel.Typography.smallLabel.textStyle(),
                        color = palette.ink,
                    )
                }
            }
        }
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
        Menu(expanded = open, onDismiss = { open = false }) {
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
                                painter = painterResource(R.drawable.bs_il_check),
                                contentDescription = null,
                                tint = palette.ink,
                                modifier = Modifier.size(Bauspiel.Size.icon),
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

/** What a finger needs, and more than a line does. */
private val SCRUBBER_HEIGHT = 48.dp

/** Where the sound is, and the time it is at. The rest of the page does not move with it. */
@Composable
private fun Playhead(playback: State<PlaybackState>, take: Take, sound: File, onSeek: (Double) -> Unit) {
    val palette = BauspielPaletteCurrent
    val total by remember(take.durationSec) {
        derivedStateOf { playback.value.durationSec.let { if (it > 0.0) it else take.durationSec }.coerceAtLeast(0.1) }
    }
    val isPlaying by remember { derivedStateOf { playback.value.isPlaying } }
    val time by remember { derivedStateOf { TimeFormatting.shownSeconds(playback.value.positionSec) } }
    // The reeds stand on the line the time is written on.
    val feet = with(LocalDensity.current) { ((SCRUBBER_HEIGHT + Line.HEIGHT.dp) / 2).roundToPx() }
    Row(
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .padding(horizontal = PAGE_EDGE - 12.dp)
            .widthIn(max = 520.dp)
            .fillMaxWidth()
            .clip(RoundedCornerShape(Bauspiel.Radius.pane))
            // Opaque: the words scroll under it.
            .background(palette.raised)
            .border(1.dp, palette.hairline, RoundedCornerShape(Bauspiel.Radius.pane))
            .padding(horizontal = 16.dp, vertical = 4.dp),
    ) {
        BauspielScrubber(
            takeId = take.id,
            sound = sound,
            isPlaying = isPlaying,
            position = { playback.value.positionSec },
            total = total,
            flagFractions = take.flags.map { ((it.offsetMs / 1000.0) / total).toFloat().coerceIn(0f, 1f) },
            onSeek = { onSeek(it * total) },
            modifier = Modifier.weight(1f).alignBy { feet },
        )
        Text(
            text = TimeFormatting.duration(time),
            style = Bauspiel.Typography.meta.textStyle(),
            color = palette.secondary,
            modifier = Modifier.alignByBaseline(),
        )
    }
}

/** Where the sound is: the line of the dictation, or a plain bar while it has none. A tap or a drag plays from there. */
@Composable
private fun BauspielScrubber(
    takeId: String,
    sound: File,
    isPlaying: Boolean,
    /** Read where the line is drawn, so that a step of the sound composes nothing. */
    position: () -> Double,
    total: Double,
    flagFractions: List<Float>,
    onSeek: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = BauspielPaletteCurrent
    val name = stringResource(R.string.action_play)
    val isMirrored = LocalLayoutDirection.current == LayoutDirection.Rtl
    val heard = heardSoFar(position, isPlaying)
    val fraction = { (position() / total).toFloat().coerceIn(0f, 1f) }
    // A screen reader is told the seconds.
    val said by remember { derivedStateOf { TimeFormatting.duration(position()) } }
    val second by remember { derivedStateOf { position().toInt() } }

    BoxWithConstraints(
        contentAlignment = Alignment.CenterStart,
        modifier = modifier
            .height(SCRUBBER_HEIGHT)
            .semantics {
                contentDescription = name
                stateDescription = said
                progressBarRangeInfo = ProgressBarRangeInfo(second.toFloat(), 0f..total.toFloat())
                setProgress { onSeek((it / total.toFloat()).coerceIn(0f, 1f)); true }
            }
            .pointerInput(onSeek, isMirrored) {
                detectTapGestures { offset -> onSeek(placeOf(offset, isMirrored)) }
            }
            .pointerInput(onSeek, isMirrored) {
                detectHorizontalDragGestures { change, _ ->
                    change.consume()
                    onSeek(placeOf(change.position, isMirrored))
                }
            },
    ) {
        val width = maxWidth
        // Once counted they stay: the time beside the line gets a digit more, and the reeds only stand closer.
        val reeds = remember(sound) { reedsAcross(width) }
        val wind by produceState(Winds.known(takeId, reeds).orEmpty(), sound) { value = Winds.of(takeId, reeds) { sound } }
        Crossfade(wind.isNotEmpty(), animationSpec = tween(Bauspiel.Motion.Ms.move), label = "line") { hasLine ->
            Box(contentAlignment = Alignment.CenterStart, modifier = Modifier.fillMaxSize()) {
                if (hasLine) {
                    PlayedLine(
                        wind = wind,
                        heard = { (heard.doubleValue / total).takeIf { isPlaying || it > 0 } },
                        modifier = Modifier.fillMaxWidth().height(Line.HEIGHT.dp),
                    )
                } else {
                    PlainBar(fraction, width)
                }
            }
        }
        // The flagged moments, where they were. They stand among the reeds, with a little air around them.
        flagFractions.forEach { flagFrac ->
            val isPassed by remember(flagFrac, total) { derivedStateOf { flagFrac <= fraction() } }
            Box(
                modifier = Modifier
                    .padding(start = (width - 8.dp) * flagFrac)
                    .offset(y = 3.dp)
                    .background(palette.raised, CircleShape)
                    .padding(horizontal = 2.dp)
                    .size(width = 4.dp, height = 16.dp)
                    .background(if (isPassed) palette.ink else palette.secondary, CircleShape),
            )
        }
    }
}

/** Where a finger is on the line, 0 to 1 from its beginning. */
private fun PointerInputScope.placeOf(finger: Offset, isMirrored: Boolean): Float {
    val place = (finger.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
    return if (isMirrored) 1f - place else place
}

@Composable
private fun PlainBar(heard: () -> Float, width: Dp) {
    val palette = BauspielPaletteCurrent
    val thumb = 14.dp
    Box(contentAlignment = Alignment.CenterStart) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(4.dp)
                .clip(RoundedCornerShape(Bauspiel.Radius.small))
                .background(palette.wellHi)
                .drawBehind {
                    val filled = (size.width * heard()).roundToInt().toFloat()
                    val from = if (layoutDirection == LayoutDirection.Rtl) size.width - filled else 0f
                    drawRect(palette.ink, topLeft = Offset(from, 0f), size = size.copy(width = filled))
                },
        )
        Box(
            modifier = Modifier
                .offset { IntOffset(((width - thumb).coerceAtLeast(0.dp).toPx() * heard()).roundToInt(), 0) }
                .size(thumb)
                .clip(RoundedCornerShape(Bauspiel.Radius.block))
                .background(palette.ink),
        )
    }
}
