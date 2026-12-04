package com.waiwai.openramble.ui.screens

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.BuildConfig
import com.waiwai.openramble.R
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.BauspielSwitch
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle

@Composable
fun SettingsScreen(
    settings: AppSettings,
    modelSetup: ModelSetup,
    dictation: DictationController,
    onOpenWords: () -> Unit,
    onOpenGuide: () -> Unit,
    onReplayWalkthrough: () -> Unit,
    onOpenLicenses: () -> Unit,
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val state by settings.state.collectAsState()
    val words by dictation.wordBook.entries.collectAsState()
    val snippets by dictation.wordBook.snippets.collectAsState()
    val takes by dictation.store.takes.collectAsState()
    val ui by dictation.ui.collectAsState()

    var confirmClearTakes by remember { mutableStateOf(false) }
    var confirmRemoveModel by remember { mutableStateOf(false) }

    val imm = remember { context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager }
    val imeEnabled = remember(imm) {
        imm?.enabledInputMethodList?.any { it.packageName == context.packageName } == true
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
                .padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            IconBlock(
                iconRes = R.drawable.bs_ic_back,
                contentDesc = "Back",
                onClick = onBack,
            )
            Text(
                text = "settings",
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                modifier = Modifier
                    .weight(1f)
                    .padding(start = 12.dp),
            )
        }

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp),
        ) {
            SectionHeader("voice keyboard")
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable {
                        runCatching {
                            context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
                        }
                    }
                    .padding(vertical = 12.dp),
            ) {
                Icon(
                    painter = painterResource(R.drawable.bs_ic_key),
                    contentDescription = null,
                    tint = palette.ink,
                    modifier = Modifier.size(20.dp),
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "OpenRamble Voice Keyboard",
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                    Text(
                        text = if (imeEnabled) {
                            "Enabled. Switch keyboards in any app to dictate offline."
                        } else {
                            "Turn on in Android keyboard settings to dictate in any app."
                        },
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                    )
                }
                if (imeEnabled) {
                    SignView(BauspielSign.DONE, size = 18.dp)
                } else {
                    Icon(
                        painter = painterResource(R.drawable.bs_ic_forward_16),
                        contentDescription = null,
                        tint = palette.grey,
                        modifier = Modifier.size(16.dp),
                    )
                }
            }
            if (imeEnabled) {
                SoftButton(
                    text = "switch keyboard",
                    onClick = { imm?.showInputMethodPicker() },
                    modifier = Modifier.padding(bottom = 8.dp),
                )
            }

            HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
            SectionHeader("your words")
            NavRow(
                title = "Dictionary & voice snippets",
                trailing = "${words.size + snippets.size}",
                onClick = onOpenWords,
            )

            HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
            SectionHeader("dictation")
            ToggleRow(
                title = "Auto-copy after stopping",
                note = "Copies each take privately so you can paste anywhere.",
                checked = state.autoCopy,
                onCheckedChange = { settings.setAutoCopy(it) },
            )
            ToggleRow(
                title = "Paragraphs & spoken lists",
                note = "Adds paragraph breaks on long pauses and formats spoken bullets.",
                checked = state.proseMode,
                onCheckedChange = { settings.setProseMode(it) },
            )
            ToggleRow(
                title = "Spoken corrections",
                note = "Say \"scratch that\" or \"отмена\" to remove the previous sentence.",
                checked = state.spokenCorrections,
                onCheckedChange = { settings.setSpokenCorrections(it) },
            )
            ToggleRow(
                title = "Developer starter dictionary",
                note = "Recognizes common engineering terms alongside Russian and English.",
                checked = state.includeStarterDictionary,
                onCheckedChange = { settings.setIncludeStarterDictionary(it) },
            )

            HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
            SectionHeader("voice model")
            Column(
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.padding(vertical = 10.dp),
            ) {
                Text(
                    text = "${modelSetup.modelName} · ${DownloadPace.size(modelSetup.byteCount)}",
                    style = Bauspiel.Typography.body.textStyle(),
                    color = palette.ink,
                )
                val kernelLabel = ui.kernels.ifEmpty { "on-device cpu" }
                Text(
                    text = "Engine kernels: $kernelLabel · 100% offline",
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.grey,
                )
                Spacer(Modifier.height(4.dp))
                QuietButton(text = "remove model", onClick = { confirmRemoveModel = true })
            }

            HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
            SectionHeader("history")
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 10.dp),
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "${takes.size} takes saved on this phone",
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                    Text(
                        text = "Recordings are excluded from cloud backup.",
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                    )
                }
                if (takes.isNotEmpty()) {
                    QuietButton(text = "clear all", onClick = { confirmClearTakes = true })
                }
            }

            HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
            SectionHeader("privacy & about")
            NavRow(title = "How It Works", onClick = onOpenGuide)
            NavRow(title = "Show walkthrough again", onClick = onReplayWalkthrough)
            NavRow(
                title = "Privacy policy",
                onClick = {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/mikwiseman/openramble#privacy"))
                    runCatching { context.startActivity(intent) }
                },
            )
            NavRow(title = "Open-source licences", onClick = onOpenLicenses)

            Spacer(Modifier.height(16.dp))
            Text(
                text = "OpenRamble ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
                modifier = Modifier.padding(bottom = 32.dp),
            )
        }
    }

    if (confirmClearTakes) {
        AlertDialog(
            onDismissRequest = { confirmClearTakes = false },
            containerColor = palette.page,
            title = { Text("clear all takes?", style = Bauspiel.Typography.heading.textStyle(), color = palette.ink) },
            text = {
                Text(
                    "All saved transcripts and audio recordings will be permanently deleted from this phone.",
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.grey,
                )
            },
            confirmButton = {
                InkButton(
                    text = "clear all",
                    onClick = {
                        confirmClearTakes = false
                        dictation.store.clearAll()
                    },
                )
            },
            dismissButton = { QuietButton(text = "cancel", onClick = { confirmClearTakes = false }) },
        )
    }

    if (confirmRemoveModel) {
        AlertDialog(
            onDismissRequest = { confirmRemoveModel = false },
            containerColor = palette.page,
            title = { Text("remove voice model?", style = Bauspiel.Typography.heading.textStyle(), color = palette.ink) },
            text = {
                Text(
                    "Frees ${DownloadPace.size(modelSetup.byteCount)}. You can download it again anytime.",
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.grey,
                )
            },
            confirmButton = {
                InkButton(
                    text = "remove",
                    onClick = {
                        confirmRemoveModel = false
                        modelSetup.removeModel()
                        onBack()
                    },
                )
            },
            dismissButton = { QuietButton(text = "cancel", onClick = { confirmRemoveModel = false }) },
        )
    }
}

@Composable
private fun SectionHeader(title: String) {
    val palette = BauspielPaletteCurrent
    Text(
        text = title,
        style = Bauspiel.Typography.smallLabel.textStyle(),
        color = palette.grey,
        modifier = Modifier.padding(top = 18.dp, bottom = 6.dp),
    )
}

@Composable
private fun ToggleRow(
    title: String,
    note: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    val palette = BauspielPaletteCurrent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onCheckedChange(!checked) }
            .padding(vertical = 10.dp),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, style = Bauspiel.Typography.body.textStyle(), color = palette.ink)
            Text(text = note, style = Bauspiel.Typography.note.textStyle(), color = palette.grey)
        }
        BauspielSwitch(checked = checked, onCheckedChange = onCheckedChange, contentDesc = title)
    }
}

@Composable
private fun NavRow(
    title: String,
    trailing: String? = null,
    onClick: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(vertical = 12.dp),
    ) {
        Text(
            text = title,
            style = Bauspiel.Typography.body.textStyle(),
            color = palette.ink,
            modifier = Modifier.weight(1f),
        )
        if (trailing != null) {
            Text(
                text = trailing,
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
                modifier = Modifier.padding(end = 8.dp),
            )
        }
        Icon(
            painter = painterResource(R.drawable.bs_ic_forward_16),
            contentDescription = null,
            tint = palette.grey,
            modifier = Modifier.size(16.dp),
        )
    }
}
