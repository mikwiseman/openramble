package com.waiwai.openramble.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle

private data class WalkthroughPage(
    val sign: BauspielSign,
    val title: String,
    val body: String,
    val tip: String,
)

private val PAGES = listOf(
    WalkthroughPage(
        sign = BauspielSign.RECORD,
        title = "speak offline.",
        body = "Tap the red block and talk. Your words appear while you speak, cleaned up and copied when you stop.",
        tip = "Speech recognition runs on this phone. Nothing leaves it.",
    ),
    WalkthroughPage(
        sign = BauspielSign.SKYLINE,
        title = "dictate in any app.",
        body = "Turn on OpenRamble Voice in Android keyboard settings to dictate directly into WhatsApp, Telegram, Gmail, or Notes.",
        tip = "You can also add the Dictate Quick Settings tile or home screen widget.",
    ),
    WalkthroughPage(
        sign = BauspielSign.DOTS,
        title = "share voice messages.",
        body = "Share any audio or video message from Telegram, WhatsApp, or Files to OpenRamble to turn it into searchable text.",
        tip = "Tap any word in a take to hear the recording from that exact word.",
    ),
    WalkthroughPage(
        sign = BauspielSign.DONE,
        title = "teach it your words.",
        body = "Add names, technical terms, and voice snippets in Settings, or import your Mac dictionary with a single link.",
        tip = "Say \"scratch that\" to remove the last sentence.",
    ),
)

@Composable
fun OnboardingScreen(
    onFinish: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    var page by remember { mutableIntStateOf(0) }
    val current = PAGES[page]

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 24.dp, vertical = 16.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.End,
        ) {
            QuietButton(text = "skip", onClick = onFinish)
        }

        Spacer(Modifier.weight(1f))

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.widthIn(max = 340.dp),
        ) {
            SignView(current.sign, size = 36.dp)
            Text(
                text = current.title,
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Text(
                text = current.body,
                style = Bauspiel.Typography.body.textStyle(),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Text(
                text = current.tip,
                style = Bauspiel.Typography.note.textStyle(),
                color = palette.grey,
                textAlign = TextAlign.Center,
            )
        }

        Spacer(Modifier.weight(1f))

        // Discrete Bauspiel step blocks
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.padding(bottom = 20.dp),
        ) {
            PAGES.indices.forEach { idx ->
                Box(
                    modifier = Modifier
                        .size(width = if (idx == page) 20.dp else 8.dp, height = 8.dp)
                        .clip(RoundedCornerShape(Bauspiel.Radius.small))
                        .background(if (idx == page) palette.ink else palette.soft3),
                )
            }
        }

        InkButton(
            text = if (page < PAGES.lastIndex) "next" else "start speaking",
            wide = true,
            onClick = {
                if (page < PAGES.lastIndex) {
                    page++
                } else {
                    onFinish()
                }
            },
        )
    }
}
