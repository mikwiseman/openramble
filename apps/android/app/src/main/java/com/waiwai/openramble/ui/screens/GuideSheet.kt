package com.waiwai.openramble.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle

@Composable
fun GuideScreen(
    onClose: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            Text(
                text = "how it works",
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                modifier = Modifier.weight(1f),
            )
            IconBlock(
                iconRes = R.drawable.bs_ic_close,
                contentDesc = "Close",
                onClick = onClose,
            )
        }

        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            GuideCard(
                title = "100% on-device speech",
                body = "OpenRamble runs its own speech recognition engine on your phone's processor using OpenRamble Voice v3. After the one-time 486 MB model download, dictation works in airplane mode.",
            )
            GuideCard(
                title = "voice keyboard in any app",
                body = "Enable OpenRamble Voice in Android keyboard settings. Tap the keyboard switcher whenever you want to dictate straight into Telegram, WhatsApp, Slack, Gmail, or Notes.",
            )
            GuideCard(
                title = "clean verbatim & commands",
                body = "Filler words and stutters are cleaned automatically. Say \"scratch that\" (or \"отмена\") to remove the last sentence, \"new line\" for a line break, or pause to start a new paragraph.",
            )
            GuideCard(
                title = "tap any word to hear it",
                body = "Every take keeps its recording on this phone until you delete it. Open a take and tap any word to play the audio from that exact moment.",
            )
            GuideCard(
                title = "share voice messages",
                body = "Share any voice note or video from Telegram, WhatsApp, or Files to OpenRamble to transcribe it completely offline.",
            )
            GuideCard(
                title = "your words & Mac sync",
                body = "Teach OpenRamble names, product terms, and voice snippets in Settings → Your words. Import or export the exact same JSON file or zero-cloud openramble:// link used on Mac and iPhone.",
            )
            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
private fun GuideCard(
    title: String,
    body: String,
) {
    val palette = BauspielPaletteCurrent
    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(Bauspiel.Radius.pane))
            .background(palette.soft.copy(alpha = 0.55f))
            .padding(16.dp),
    ) {
        Text(
            text = title,
            style = Bauspiel.Typography.label.textStyle(),
            color = palette.ink,
        )
        Text(
            text = body,
            style = Bauspiel.Typography.note.textStyle(),
            color = palette.grey,
        )
    }
}

@Composable
fun LicensesScreen(
    onClose: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val text = remember {
        buildString {
            for ((title, asset) in listOf(
                "OpenRamble (MIT)" to "LICENSE.txt",
                "Third-party notices" to "THIRD_PARTY_LICENSES.md",
                "Geologica Font (SIL OFL 1.1)" to "Geologica-OFL.txt",
            )) {
                appendLine("=== $title ===")
                appendLine()
                runCatching {
                    appendLine(context.assets.open(asset).bufferedReader().use { it.readText() })
                }
                appendLine()
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            IconBlock(
                iconRes = R.drawable.bs_ic_back,
                contentDesc = "Back",
                onClick = onClose,
            )
            Text(
                text = "licences",
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                modifier = Modifier.padding(start = 12.dp),
            )
        }
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            Text(
                text = text,
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
            )
            Spacer(Modifier.height(24.dp))
        }
    }
}
