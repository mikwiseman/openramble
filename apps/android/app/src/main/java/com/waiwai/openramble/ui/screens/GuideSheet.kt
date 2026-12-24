package com.waiwai.openramble.ui.screens

import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.LicenceText
import com.waiwai.openramble.ui.components.AnyText
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.PageTitle
import com.waiwai.openramble.ui.components.ToCome
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
fun GuideScreen(
    modelMegabytes: Int,
    onClose: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.ground)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        PageBar(onClose) { PageTitle(labelResource(R.string.guide_title)) }

        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = PAGE_EDGE, vertical = 8.dp),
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
            GuideCard(R.string.words_title, stringResource(R.string.guide_dictionary_body))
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
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(Bauspiel.Radius.pane))
            .background(palette.sheet)
            .border(1.dp, palette.hairline, RoundedCornerShape(Bauspiel.Radius.pane))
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
            color = palette.secondary,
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
    val documents by produceState(emptyList<Pair<String, String>>()) {
        value = withContext(Dispatchers.IO) {
            listOf(
                "OpenRamble (MIT)" to "LICENSE.txt",
                "Third-party notices" to "THIRD_PARTY_LICENSES.md",
                "Onest Font (SIL OFL 1.1)" to "Onest-OFL.txt",
            ).map { (title, asset) ->
                title to runCatching { context.assets.open(asset).bufferedReader().use { it.readText() } }.getOrDefault("")
            }.map { (title, text) -> title to LicenceText.unwrapped(text) }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.sheet)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        PageBar(onClose) { PageTitle(labelResource(R.string.licences_title)) }
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = PAGE_EDGE, vertical = 8.dp),
        ) {
            if (documents.isEmpty()) ToCome()
            for ((title, text) in documents) {
                Text(title, style = Bauspiel.Typography.label.contentStyle(), color = palette.ink)
                AnyText(
                    text = text,
                    style = Bauspiel.Typography.meta.contentStyle(),
                    color = palette.secondary,
                    modifier = Modifier.padding(top = 8.dp, bottom = 24.dp),
                )
            }
        }
    }
}
