package com.waiwai.openramble.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.PageTitle
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle

/**
 * The language of the app's own text: every language under the name its
 * speakers use, the device's own languages first.
 */
@Composable
fun LanguageScreen(
    onChoose: (String) -> Unit,
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val deviceTags = remember { AppLanguage.deviceTags(context) }
    val languages = remember { AppLanguage.ordered(deviceTags) }
    val ownCount = remember { deviceTags.mapNotNull(AppLanguage::supported).distinct().size }
    val current = remember { AppLanguage.current(context) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.sheet)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        PageBar(onBack) { PageTitle(labelResource(R.string.settings_section_language)) }

        LazyColumn(
            contentPadding = PaddingValues(start = PAGE_EDGE, end = PAGE_EDGE, bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item {
                Text(
                    text = stringResource(R.string.language_note),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.secondary,
                    modifier = Modifier.padding(top = 8.dp, bottom = 12.dp),
                )
            }
            itemsIndexed(languages, key = { _, language -> language.tag }) { index, language ->
                // One line parts the device's own languages from the rest.
                if (index == ownCount && ownCount > 0) {
                    HorizontalDivider(
                        thickness = 1.dp,
                        color = palette.hairline,
                        modifier = Modifier.padding(vertical = 8.dp),
                    )
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable(role = Role.RadioButton) {
                            if (language.tag != current) onChoose(language.tag)
                        }
                        .semantics { selected = language.tag == current }
                        .padding(vertical = 12.dp),
                ) {
                    Text(
                        text = language.name,
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                        modifier = Modifier.weight(1f),
                    )
                    if (language.tag == current) {
                        Icon(painterResource(R.drawable.bs_il_check), null, tint = palette.ink, modifier = Modifier.size(Bauspiel.Size.icon))
                    }
                }
            }
        }
    }
}
