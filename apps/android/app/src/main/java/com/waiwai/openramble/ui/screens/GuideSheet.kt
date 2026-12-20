package com.waiwai.openramble.ui.screens

import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.isolated
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle

@Composable
fun GuideScreen(
    modelName: String,
    modelMegabytes: Int,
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
                text = labelResource(R.string.guide_title),
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                modifier = Modifier.weight(1f),
            )
            IconBlock(
                iconRes = R.drawable.bs_il_close,
                contentDesc = stringResource(R.string.action_close),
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
                title = R.string.guide_noisy_title,
                body = stringResource(R.string.guide_noisy_body),
            )
            GuideCard(
                title = R.string.guide_on_phone_title,
                body = stringResource(R.string.guide_on_phone_body),
            )
            GuideCard(R.string.guide_keyboard_title, stringResource(R.string.guide_keyboard_body))
            GuideCard(R.string.guide_clean_title, stringResource(R.string.guide_clean_body))
            GuideCard(R.string.guide_words_title, stringResource(R.string.guide_words_body))
            GuideCard(R.string.guide_share_title, stringResource(R.string.guide_share_body))
            GuideCard(R.string.guide_sync_title, stringResource(R.string.guide_sync_body))
            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
private fun GuideCard(
    @StringRes title: Int,
    body: String,
) {
    val palette = BauspielPaletteCurrent
    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(Bauspiel.Radius.pane))
            .background(palette.card)
            .border(1.dp, palette.divider, RoundedCornerShape(Bauspiel.Radius.pane))
            .padding(16.dp),
    ) {
        Text(
            text = labelResource(title),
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
    // The licences are documents in English: their headings are their names.
    val text = remember {
        buildString {
            for ((title, asset) in listOf(
                "OpenRamble (MIT)" to "LICENSE.txt",
                "Third-party notices" to "THIRD_PARTY_LICENSES.md",
                "Onest Font (SIL OFL 1.1)" to "Onest-OFL.txt",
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
                iconRes = R.drawable.bs_il_back,
                contentDesc = stringResource(R.string.action_back),
                onClick = onClose,
            )
            Text(
                text = labelResource(R.string.licences_title),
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
                style = Bauspiel.Typography.meta.contentStyle(),
                color = palette.grey,
            )
            Spacer(Modifier.height(24.dp))
        }
    }
}
