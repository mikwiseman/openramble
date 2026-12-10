package com.waiwai.openramble.ui.screens

import androidx.annotation.DrawableRes
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.TourTopic
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SkylineView
import com.waiwai.openramble.ui.components.WritingDots
import com.waiwai.openramble.ui.components.labelCase
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.delay

/*
 * The first run's pictures. Each is drawn from the same blocks as the app,
 * colour only where a sign is, and says nothing to TalkBack: the sentence
 * beside it carries the meaning.
 */

private val PaneShape = RoundedCornerShape(Bauspiel.Radius.pane)
private val BlockShape = RoundedCornerShape(Bauspiel.Radius.block)

/** A quiet grey pane the pictures sit on. */
@Composable
private fun Pane(
    modifier: Modifier = Modifier,
    content: @Composable BoxScope.() -> Unit,
) {
    Box(
        modifier = modifier
            .fillMaxWidth()
            .clip(PaneShape)
            .background(BauspielPaletteCurrent.soft)
            .clearAndSetSemantics {},
        content = content,
    )
}

private enum class DemoPhase { REST, LISTENING, WRITING, DONE }

/**
 * The welcome's demonstration, in a loop: a sentence is said word by word
 * under a live red skyline, written (blue dots), and lands as text (green).
 * With animations off it shows the finished take.
 */
@Composable
internal fun WelcomeDemo(spoken: String, typed: String, animate: Boolean) {
    val palette = BauspielPaletteCurrent
    val words = remember(spoken) { spoken.split(' ') }
    var phase by remember { mutableStateOf(if (animate) DemoPhase.REST else DemoPhase.DONE) }
    var said by remember { mutableIntStateOf(if (animate) 0 else words.size) }

    LaunchedEffect(spoken, animate) {
        if (!animate) return@LaunchedEffect
        while (true) {
            phase = DemoPhase.REST
            said = 0
            delay(1_100L)
            phase = DemoPhase.LISTENING
            for (count in 1..words.size) {
                said = count
                delay(260L)
            }
            delay(300L)
            phase = DemoPhase.WRITING
            delay(900L)
            phase = DemoPhase.DONE
            delay(3_200L)
        }
    }

    Pane {
        Column(Modifier.padding(20.dp)) {
            DemoLabel(R.string.first_run_you_say) {
                when (phase) {
                    DemoPhase.REST -> SignView(BauspielSign.RECORD, size = 20.dp)
                    DemoPhase.LISTENING -> SkylineView(
                        heights = List(5) { column -> 1 + (said * 3 + column * 2) % 5 },
                        blockSize = 3.dp,
                        gap = 1.dp,
                    )
                    DemoPhase.WRITING, DemoPhase.DONE -> Unit
                }
            }
            Spacer(Modifier.height(6.dp))
            // Every word is laid out from the start, so the pane never jumps
            // as they appear; the ones not yet said are drawn clear.
            Text(
                text = buildAnnotatedString {
                    words.forEachIndexed { index, word ->
                        if (index > 0) append(' ')
                        if (index < said) {
                            append(word)
                        } else {
                            withStyle(SpanStyle(color = Color.Transparent)) { append(word) }
                        }
                    }
                },
                style = Bauspiel.Typography.wordsSmall.contentStyle(),
                color = palette.grey,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(18.dp))
            DemoLabel(R.string.first_run_it_types) {
                AnimatedContent(
                    targetState = phase,
                    transitionSpec = { fadeIn(tween(Bauspiel.Motion.Ms.doneIn)) togetherWith fadeOut(tween(100)) },
                    label = "demoSign",
                ) { now ->
                    when (now) {
                        DemoPhase.WRITING -> WritingDots(dotSize = 5.dp)
                        DemoPhase.DONE -> SignView(BauspielSign.DONE, size = 20.dp)
                        DemoPhase.REST, DemoPhase.LISTENING -> Spacer(Modifier.size(20.dp))
                    }
                }
            }
            Spacer(Modifier.height(6.dp))
            val shown by animateFloatAsState(
                targetValue = if (phase == DemoPhase.DONE) 1f else 0f,
                animationSpec = tween(Bauspiel.Motion.Ms.settle, easing = Bauspiel.Motion.Curves.out),
                label = "demoTyped",
            )
            Text(
                text = typed,
                style = Bauspiel.Typography.words.contentStyle(),
                color = palette.ink.copy(alpha = shown),
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

/** A small label with the sign that belongs to it at the far end. */
@Composable
private fun DemoLabel(label: Int, sign: @Composable () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .height(22.dp),
    ) {
        Text(
            text = labelResource(label),
            style = Bauspiel.Typography.smallLabel.textStyle(),
            color = BauspielPaletteCurrent.grey,
            modifier = Modifier.weight(1f),
        )
        sign()
    }
}

/**
 * Android's own question, drawn before it appears, with the answer to pick
 * in ink. The words are the system's, so the person recognises the real one.
 */
@Composable
internal fun SystemQuestionPicture(
    question: String,
    answers: List<String>,
    chosen: Int,
    @DrawableRes icon: Int? = null,
) {
    val palette = BauspielPaletteCurrent
    Pane {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 20.dp),
        ) {
            if (icon != null) {
                Icon(painterResource(icon), contentDescription = null, tint = palette.ink, modifier = Modifier.size(28.dp))
            } else {
                AppMark(size = 40.dp)
            }
            Spacer(Modifier.height(12.dp))
            Text(
                text = question,
                style = Bauspiel.Typography.body.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(14.dp))
            answers.forEachIndexed { index, answer ->
                val picked = index == chosen
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 3.dp)
                        .height(40.dp)
                        .clip(BlockShape)
                        .background(if (picked) palette.ink else palette.page),
                ) {
                    Text(
                        text = answer,
                        style = Bauspiel.Typography.labelCompact.textStyle(),
                        color = if (picked) palette.onInk else palette.grey,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

/**
 * OpenRamble's own mark on the launcher icon's light disc, as the home screen
 * shows it: in dark mode too, where its black bars would vanish on the page.
 */
@Composable
internal fun AppMark(size: Dp) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(size)
            .clip(CircleShape)
            .background(Bauspiel.LightPalette.page),
    ) {
        // The mark fills about 40% of the icon's 108-unit canvas.
        Image(
            painter = painterResource(R.drawable.ic_launcher_foreground),
            contentDescription = null,
            modifier = Modifier.size(size * 1.8f),
        )
    }
}

/**
 * Android's list of keyboards with OpenRamble Voice being switched on, in a
 * loop: the one thing to do on the screen it opens.
 */
@Composable
internal fun KeyboardListPicture(animate: Boolean) {
    val palette = BauspielPaletteCurrent
    var on by remember { mutableStateOf(!animate) }
    LaunchedEffect(animate) {
        if (!animate) return@LaunchedEffect
        while (true) {
            on = false
            delay(1_400L)
            on = true
            delay(2_400L)
        }
    }
    Pane {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.padding(horizontal = 18.dp, vertical = 16.dp),
        ) {
            KeyboardRow(name = null, on = true, picked = false)
            KeyboardRow(name = stringResource(R.string.ime_name), on = on, picked = true)
            KeyboardRow(name = null, on = false, picked = false)
        }
    }
}

@Composable
private fun KeyboardRow(name: String?, on: Boolean?, picked: Boolean) {
    val palette = BauspielPaletteCurrent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .height(44.dp)
            .clip(BlockShape)
            .background(palette.page)
            .then(if (picked) Modifier.border(2.dp, palette.ink, BlockShape) else Modifier)
            .padding(horizontal = 14.dp),
    ) {
        Box(Modifier.weight(1f)) {
            if (name != null) {
                Text(
                    text = name,
                    style = Bauspiel.Typography.labelCompact.contentStyle(),
                    color = palette.ink,
                    maxLines = 1,
                )
            } else {
                Bar(width = 96.dp)
            }
        }
        if (on != null) MiniSwitch(on)
    }
}

/** A switch as Android draws one, small: ink when on. */
@Composable
private fun MiniSwitch(on: Boolean) {
    val palette = BauspielPaletteCurrent
    val track by animateColorAsState(if (on) palette.ink else palette.soft3, tween(Bauspiel.Motion.Ms.slide), label = "miniTrack")
    val knob by animateDpAsState(if (on) 16.dp else 0.dp, tween(Bauspiel.Motion.Ms.move, easing = Bauspiel.Motion.Curves.out), label = "miniKnob")
    Box(
        contentAlignment = Alignment.CenterStart,
        modifier = Modifier
            .size(width = 38.dp, height = 22.dp)
            .clip(BlockShape)
            .background(track)
            .padding(3.dp),
    ) {
        Box(
            Modifier
                .offset(x = knob)
                .size(16.dp)
                .clip(RoundedCornerShape(Bauspiel.Radius.small))
                .background(palette.page),
        )
    }
}

/** A grey line standing for text the picture does not need to say. */
@Composable
private fun Bar(width: Dp, height: Dp = 8.dp, color: Color = BauspielPaletteCurrent.soft3) {
    Box(
        Modifier
            .size(width, height)
            .clip(RoundedCornerShape(Bauspiel.Radius.small))
            .background(color),
    )
}

/** The red block, drawn small. */
@Composable
private fun MiniRecord(size: Dp) {
    val palette = BauspielPaletteCurrent
    Box(Modifier.size(width = size, height = size + size / 14)) {
        Box(
            Modifier
                .offset(y = size / 14)
                .size(size)
                .clip(CircleShape)
                .background(palette.redRim),
        )
        Box(
            Modifier
                .size(size)
                .clip(CircleShape)
                .background(palette.red),
        )
    }
}

/** The tour's picture for one topic. Every picture has the same height, so the tour never jumps. */
@Composable
internal fun TourPicture(topic: TourTopic, example: Pair<String, String>, animate: Boolean) {
    Pane(Modifier.height(212.dp)) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .fillMaxSize()
                .padding(20.dp),
        ) {
            when (topic) {
                TourTopic.CLEAN_UP -> SaidAndTyped(example.first, example.second)
                TourTopic.KEYBOARD -> KeyboardScene()
                TourTopic.TILE -> TileScene()
                TourTopic.WIDGET -> WidgetScene()
                TourTopic.FILES -> FilesScene()
                TourTopic.HISTORY -> HistoryScene()
                TourTopic.WORDS -> SaidAndTyped(
                    stringResource(R.string.first_run_tour_words_example),
                    "you@example.com",
                    icon = R.drawable.bs_ic_snippets,
                )
                TourTopic.LANGUAGES -> LanguagesScene(animate)
            }
        }
    }
}

/** What was said, grey, over what was typed, ink. */
@Composable
private fun SaidAndTyped(said: String, typed: String, @DrawableRes icon: Int? = null) {
    val palette = BauspielPaletteCurrent
    Column(Modifier.fillMaxWidth()) {
        DemoLabel(R.string.first_run_you_say) {
            if (icon != null) {
                Icon(painterResource(icon), contentDescription = null, tint = palette.grey, modifier = Modifier.size(16.dp))
            }
        }
        Spacer(Modifier.height(4.dp))
        Text(
            text = said,
            style = Bauspiel.Typography.wordsSmall.contentStyle(),
            color = palette.grey,
            maxLines = 3,
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(14.dp))
        DemoLabel(R.string.first_run_it_types) { SignView(BauspielSign.DONE, size = 16.dp) }
        Spacer(Modifier.height(4.dp))
        Text(
            text = typed,
            style = Bauspiel.Typography.words.contentStyle(),
            color = palette.ink,
            maxLines = 2,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

/** Android's keyboard picker with OpenRamble Voice to choose. */
@Composable
internal fun KeyboardPickerPicture() {
    val palette = BauspielPaletteCurrent
    Pane {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.padding(horizontal = 18.dp, vertical = 16.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(44.dp)
                    .clip(BlockShape)
                    .background(palette.page)
                    .padding(horizontal = 14.dp),
            ) {
                Box(Modifier.weight(1f)) { Bar(width = 96.dp) }
                SignView(BauspielSign.DONE, size = 16.dp)
            }
            KeyboardRow(name = stringResource(R.string.ime_name), on = null, picked = true)
        }
    }
}

/** The OpenRamble keyboard as it opens: recent takes above the red block, "abc" back to the usual one. */
@Composable
internal fun KeyboardPicture() {
    Pane {
        Box(Modifier.padding(16.dp)) { KeyboardScene() }
    }
}

/** The OpenRamble keyboard: recent takes above the red block, "abc" back to the usual keyboard. */
@Composable
private fun KeyboardScene() {
    val palette = BauspielPaletteCurrent
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxWidth()
            .clip(BlockShape)
            .background(palette.page)
            .padding(12.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
            repeat(2) {
                Box(
                    contentAlignment = Alignment.CenterStart,
                    modifier = Modifier
                        .weight(1f)
                        .height(28.dp)
                        .clip(BlockShape)
                        .background(palette.soft)
                        .padding(horizontal = 10.dp),
                ) { Bar(width = if (it == 0) 72.dp else 48.dp, height = 6.dp) }
            }
        }
        Spacer(Modifier.height(14.dp))
        MiniRecord(56.dp)
        Spacer(Modifier.height(14.dp))
        // The keys keep their places in every language, as on the keyboard itself.
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Key(Modifier.width(52.dp)) {
                    Text(
                        text = labelResource(R.string.ime_abc),
                        style = Bauspiel.Typography.smallLabel.textStyle(),
                        color = palette.ink,
                        maxLines = 1,
                    )
                }
                Key(Modifier.weight(1f)) {}
                Key(Modifier.width(52.dp)) {
                    Icon(painterResource(R.drawable.bs_ic_back_16), contentDescription = null, tint = palette.ink, modifier = Modifier.size(14.dp))
                }
            }
        }
    }
}

@Composable
private fun Key(modifier: Modifier, content: @Composable BoxScope.() -> Unit) {
    val palette = BauspielPaletteCurrent
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .height(30.dp)
            .clip(BlockShape)
            .background(palette.soft),
        content = content,
    )
}

/** Quick Settings, pulled down: the Dictate tile among the others. */
@Composable
private fun TileScene() {
    val palette = BauspielPaletteCurrent
    Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PlainTile(Modifier.weight(1f))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .weight(1f)
                    .height(56.dp)
                    .clip(RoundedCornerShape(28.dp))
                    .background(palette.page)
                    .border(2.dp, palette.ink, RoundedCornerShape(28.dp))
                    .padding(horizontal = 14.dp),
            ) {
                SignView(BauspielSign.RECORD, size = 20.dp)
                Spacer(Modifier.width(10.dp))
                Text(
                    text = stringResource(R.string.tile_label),
                    style = Bauspiel.Typography.labelCompact.textStyle(),
                    color = palette.ink,
                    maxLines = 1,
                )
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PlainTile(Modifier.weight(1f))
            PlainTile(Modifier.weight(1f))
        }
    }
}

@Composable
private fun PlainTile(modifier: Modifier) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .height(56.dp)
            .clip(RoundedCornerShape(28.dp))
            .background(BauspielPaletteCurrent.soft2)
            .padding(horizontal = 16.dp),
    ) {
        Box(
            Modifier
                .size(18.dp)
                .clip(CircleShape)
                .background(BauspielPaletteCurrent.soft3),
        )
        Spacer(Modifier.width(10.dp))
        Bar(width = 48.dp)
    }
}

/** A home screen with the OpenRamble widget beside the apps. */
@Composable
private fun WidgetScene() {
    val palette = BauspielPaletteCurrent
    Row(
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically),
            modifier = Modifier
                .weight(1.2f)
                .height(132.dp)
                .clip(RoundedCornerShape(Bauspiel.Radius.pane))
                .background(palette.page)
                .border(2.dp, palette.ink, RoundedCornerShape(Bauspiel.Radius.pane))
                .padding(10.dp),
        ) {
            MiniRecord(48.dp)
            Text(
                text = stringResource(R.string.widget_label),
                style = Bauspiel.Typography.smallLabel.textStyle(),
                color = palette.ink,
                maxLines = 2,
                textAlign = TextAlign.Center,
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.weight(1f)) {
            repeat(2) {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    repeat(2) {
                        Box(
                            Modifier
                                .weight(1f)
                                .height(60.dp)
                                .clip(RoundedCornerShape(Bauspiel.Radius.pane))
                                .background(palette.soft2),
                        )
                    }
                }
            }
        }
    }
}

/** A voice message from another app, and its words written under it. */
@Composable
private fun FilesScene() {
    val palette = BauspielPaletteCurrent
    val heights = listOf(6, 12, 18, 10, 22, 14, 8, 16, 20, 12, 6, 14, 18, 8, 12, 6)
    Column(Modifier.fillMaxWidth()) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .clip(RoundedCornerShape(18.dp))
                .background(palette.page)
                .padding(horizontal = 12.dp, vertical = 10.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(32.dp)
                    .clip(CircleShape)
                    .background(palette.ink),
            ) {
                Icon(painterResource(R.drawable.bs_ic_play_16), contentDescription = null, tint = palette.onInk, modifier = Modifier.size(14.dp))
            }
            Spacer(Modifier.width(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(3.dp), verticalAlignment = Alignment.CenterVertically) {
                heights.forEach { Bar(width = 3.dp, height = it.dp, color = palette.grey) }
            }
        }
        Spacer(Modifier.height(16.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            SignView(BauspielSign.DONE, size = 16.dp)
            Spacer(Modifier.width(10.dp))
            Bar(width = 168.dp, color = palette.ink)
        }
        Spacer(Modifier.height(10.dp))
        Bar(width = 220.dp, color = palette.ink)
        Spacer(Modifier.height(10.dp))
        Bar(width = 132.dp, color = palette.ink)
    }
}

/** A search over past takes, one word found in them. */
@Composable
private fun HistoryScene() {
    val palette = BauspielPaletteCurrent
    Column(Modifier.fillMaxWidth()) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .height(36.dp)
                .clip(BlockShape)
                .background(palette.page)
                .padding(horizontal = 12.dp),
        ) {
            Icon(painterResource(R.drawable.bs_ic_search_16), contentDescription = null, tint = palette.ink, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(10.dp))
            Bar(width = 56.dp, color = palette.ink)
        }
        Spacer(Modifier.height(14.dp))
        repeat(3) { row ->
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(vertical = 7.dp),
            ) {
                Bar(width = if (row == 1) 40.dp else 88.dp)
                Spacer(Modifier.width(6.dp))
                if (row == 1) {
                    Bar(width = 56.dp, height = 14.dp, color = palette.ink)
                    Spacer(Modifier.width(6.dp))
                }
                Bar(width = if (row == 1) 64.dp else 112.dp)
                Spacer(Modifier.weight(1f))
                if (row == 1) {
                    Icon(painterResource(R.drawable.bs_ic_sound_16), contentDescription = null, tint = palette.ink, modifier = Modifier.size(16.dp))
                }
            }
        }
    }
}

/** Hello in every language the phone hears, one lit at a time. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LanguagesScene(animate: Boolean) {
    val palette = BauspielPaletteCurrent
    var lit by remember { mutableIntStateOf(0) }
    LaunchedEffect(animate) {
        if (!animate) return@LaunchedEffect
        while (true) {
            delay(700L)
            lit = (lit + 1) % TourTopic.greetings.size
        }
    }
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        TourTopic.greetings.forEachIndexed { index, hello ->
            val on = index == lit
            Text(
                text = hello,
                style = Bauspiel.Typography.smallLabel.contentStyle(),
                color = if (on) palette.onInk else palette.ink,
                maxLines = 1,
                modifier = Modifier
                    .clip(BlockShape)
                    .background(if (on) palette.ink else palette.page)
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            )
        }
    }
}

/** One of the four signs and what it means. */
@Composable
internal fun SignMeaning(sign: BauspielSign, label: String, meaning: String, modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    Column(modifier) {
        SignView(sign, size = 28.dp)
        Spacer(Modifier.height(10.dp))
        Text(
            text = labelCase(label),
            style = Bauspiel.Typography.label.textStyle(),
            color = palette.ink,
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = meaning,
            style = Bauspiel.Typography.note.textStyle(),
            color = palette.grey,
        )
    }
}
