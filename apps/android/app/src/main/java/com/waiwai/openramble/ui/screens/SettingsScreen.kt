package com.waiwai.openramble.ui.screens

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.waiwai.openramble.BuildConfig
import com.waiwai.openramble.R
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.Appearance
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.ModelManifest
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.model.ToneStyle
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.BauspielSwitch
import com.waiwai.openramble.ui.components.Beside
import com.waiwai.openramble.ui.components.DangerButton
import com.waiwai.openramble.ui.components.Menu
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.PageTitle
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.isolated
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle

@Composable
fun SettingsScreen(
    settings: AppSettings,
    modelSetup: ModelSetup,
    dictation: DictationController,
    onOpenWords: () -> Unit,
    deviceCount: Int,
    onOpenDevices: () -> Unit,
    onOpenLanguage: () -> Unit,
    onOpenGuide: () -> Unit,
    onOpenVoiceLockTeaching: () -> Unit,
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
    val voices by dictation.keptVoices.collectAsState()
    val speakerDownloading by modelSetup.speakerDownloading.collectAsState()
    val speakerFailure = modelSetup.speakerFailure.collectAsState().value
    val activeManifest by modelSetup.activeManifest.collectAsState()
    val upgradeAvailable by modelSetup.upgradeAvailable.collectAsState()
    val upgradePhase by modelSetup.upgradePhase.collectAsState()

    var confirmClearTakes by rememberSaveable { mutableStateOf(false) }
    // A shorter time to keep dictations, until the person agrees to what it deletes.
    var askedKeeping by rememberSaveable { mutableStateOf<KeepDictations?>(null) }
    var confirmRemoveModel by rememberSaveable { mutableStateOf(false) }
    var confirmResetVoiceLock by rememberSaveable { mutableStateOf(false) }
    val megabytes = DownloadPace.megabytes(activeManifest.totalBytes + modelSetup.speakerByteCount)
    val upgradeMegabytes = DownloadPace.megabytes(modelSetup.manifest.totalBytes)


    val imm = remember { context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager }
    var imeEnabled by remember {
        mutableStateOf(
            imm?.enabledInputMethodList?.any { it.packageName == context.packageName } == true,
        )
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        imeEnabled = imm?.enabledInputMethodList?.any { it.packageName == context.packageName } == true
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.ground)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        PageBar(onBack) { PageTitle(labelResource(R.string.settings_title)) }

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = PAGE_EDGE),
        ) {
            val voiceLockStatus = when {
                speakerDownloading -> stringResource(R.string.settings_voice_lock_getting_ready)
                speakerFailure != null -> stringResource(Wording.modelFailure(speakerFailure))
                voices.unreadable -> stringResource(R.string.settings_voice_lock_unreadable)
                voices.isKnown -> stringResource(R.string.settings_voice_lock_known)
                state.voiceLockEnabled && dictation.voiceLockModelReady -> stringResource(
                    R.string.settings_voice_lock_learning,
                    voices.begunSeconds(dictation.activeInputDeviceUid).coerceIn(0.0, 12.0).toInt(),
                )
                else -> stringResource(R.string.settings_voice_lock_once)
            }

            Spacer(Modifier.height(8.dp))
            SettingsCard {
                ToggleRow(
                    title = stringResource(R.string.settings_voice_lock),
                    note = stringResource(R.string.settings_voice_lock_note),
                    checked = state.voiceLockEnabled,
                    onCheckedChange = { settings.setVoiceLockEnabled(it) },
                )
                Beside(
                    gap = 12.dp,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = ROW_EDGE, vertical = 12.dp),
                    words = {
                        Text(
                            text = voiceLockStatus,
                            style = Bauspiel.Typography.note.textStyle(),
                            color = palette.secondary,
                        )
                    },
                ) {
                    if (dictation.voiceLockModelReady) {
                        SoftButton(
                            text = stringResource(
                                if (voices.isKnown) R.string.settings_voice_lock_teach_again else R.string.settings_voice_lock_teach,
                            ),
                            onClick = onOpenVoiceLockTeaching,
                        )
                    } else if (!speakerDownloading) {
                        SoftButton(
                            text = stringResource(R.string.action_download),
                            onClick = { modelSetup.downloadSpeakerModel() },
                        )
                    }
                }
                if (!voices.isEmpty) {
                    DeleteRow(stringResource(R.string.settings_voice_lock_reset)) { confirmResetVoiceLock = true }
                }
            }

            SectionHeader(R.string.settings_section_dictation)
            SettingsCard {
                ToggleRow(
                    title = stringResource(R.string.settings_auto_copy),
                    note = stringResource(R.string.settings_auto_copy_note),
                    checked = state.autoCopy,
                    onCheckedChange = { settings.setAutoCopy(it) },
                )
                ToggleRow(
                    title = stringResource(R.string.settings_show_words),
                    note = stringResource(R.string.settings_show_words_note),
                    checked = state.showWordsWhileTalking,
                    onCheckedChange = { settings.setShowWordsWhileTalking(it) },
                )
                ChoiceRow(
                    title = R.string.settings_style,
                    options = ToneStyle.pillChoices,
                    label = Wording::toneStyle,
                    selected = if (state.toneStyle in ToneStyle.pillChoices) state.toneStyle else ToneStyle.AUTO,
                    onSelect = { settings.setToneStyle(it) },
                )
                NavRow(
                    title = stringResource(R.string.words_title),
                    trailing = (words.size + snippets.size).takeIf { it > 0 }?.toString(),
                    onClick = onOpenWords,
                )
                NavRow(
                    title = stringResource(R.string.devices_title),
                    trailing = deviceCount.takeIf { it > 0 }?.toString(),
                    onClick = onOpenDevices,
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { runCatching { context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS)) } }
                        .padding(horizontal = ROW_EDGE, vertical = 12.dp),
                ) {
                    RowText(
                        stringResource(R.string.settings_keyboard_name),
                        stringResource(if (imeEnabled) R.string.settings_keyboard_on else R.string.settings_keyboard_off),
                    )
                    if (imeEnabled) SignView(BauspielSign.DONE, size = Bauspiel.Size.icon) else Chevron()
                }
            }

            if (upgradeAvailable) {
                SectionHeader(R.string.settings_section_model)
                SettingsCard {
                    Column(
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = ROW_EDGE, vertical = 12.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.model_name_and_size, modelName(modelSetup.manifest), upgradeMegabytes),
                            style = Bauspiel.Typography.body.textStyle(),
                            color = palette.ink,
                        )
                        ModelProgress(
                            phase = upgradePhase,
                            horizontalAlignment = Alignment.Start,
                        )
                        when (upgradePhase) {
                            ModelPhase.Absent -> SoftButton(
                                text = stringResource(R.string.setup_download, upgradeMegabytes),
                                onClick = { modelSetup.downloadUpgrade() },
                            )
                            is ModelPhase.Downloading -> QuietButton(
                                text = stringResource(R.string.action_cancel),
                                onClick = { modelSetup.cancelUpgrade() },
                            )
                            is ModelPhase.Failed -> SoftButton(
                                text = stringResource(R.string.action_try_again),
                                onClick = { modelSetup.downloadUpgrade() },
                            )
                            ModelPhase.Checking, ModelPhase.Removing, ModelPhase.Verifying, is ModelPhase.Ready -> Unit
                        }
                    }
                }
            }

            SectionHeader(R.string.history_title)
            SettingsCard {
                ChoiceRow(
                    title = R.string.settings_keep_dictations,
                    options = KeepDictations.entries,
                    label = ::keepDictationsLabel,
                    selected = state.keepDictations,
                    onSelect = { choice ->
                        if (dictation.deletesDictations(choice)) askedKeeping = choice else settings.setKeepDictations(choice)
                    },
                )
                ToggleRow(
                    title = stringResource(R.string.settings_cover_history),
                    note = stringResource(R.string.settings_cover_history_note),
                    checked = state.coverHistoryText,
                    onCheckedChange = { settings.setCoverHistoryText(it) },
                )
                ToggleRow(
                    title = stringResource(R.string.settings_block_screenshots),
                    note = stringResource(R.string.settings_block_screenshots_note),
                    checked = state.blockScreenshots,
                    onCheckedChange = { settings.setBlockScreenshots(it) },
                )
                if (takes.isNotEmpty()) {
                    DeleteRow(stringResource(R.string.settings_clear_all)) { confirmClearTakes = true }
                }
            }
            Text(
                text = "${pluralStringResource(R.plurals.settings_takes_saved, takes.size, takes.size)}. ${stringResource(R.string.settings_backup_note)}",
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.secondary,
                modifier = Modifier.padding(horizontal = ROW_EDGE, vertical = 8.dp),
            )

            SectionHeader(R.string.app_name)
            SettingsCard {
                ChoiceRow(
                    title = R.string.appearance_title,
                    options = Appearance.entries,
                    label = { choice ->
                        when (choice) {
                            Appearance.SYSTEM -> R.string.appearance_system
                            Appearance.LIGHT -> R.string.appearance_light
                            Appearance.DARK -> R.string.appearance_dark
                        }
                    },
                    selected = state.appearance,
                    onSelect = settings::setAppearance,
                )
                NavRow(
                    title = stringResource(R.string.settings_section_language),
                    trailing = remember(context) { AppLanguage.name(AppLanguage.current(context)) },
                    onClick = onOpenLanguage,
                )
                NavRow(title = stringResource(R.string.guide_title), onClick = onOpenGuide)
                NavRow(title = labelResource(R.string.settings_walkthrough), onClick = onReplayWalkthrough)
                NavRow(
                    title = stringResource(R.string.settings_privacy_policy),
                    onClick = {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/mikwiseman/openramble/blob/main/docs/privacy.md"))
                        runCatching { context.startActivity(intent) }
                    },
                )
                NavRow(title = stringResource(R.string.settings_licences), onClick = onOpenLicenses)
                DeleteRow(labelResource(R.string.settings_remove_model)) { confirmRemoveModel = true }
            }

            val version = isolated("${stringResource(R.string.app_name)} ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
            Text(
                text = "$version · ${stringResource(R.string.model_name_and_size, modelName(activeManifest), megabytes)}",
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.secondary,
                modifier = Modifier.padding(start = ROW_EDGE, end = ROW_EDGE, top = 12.dp, bottom = 32.dp),
            )
        }
    }

    askedKeeping?.let { choice ->
        AlertDialog(
            onDismissRequest = { askedKeeping = null },
            containerColor = palette.raised,
            title = {
                Text(
                    labelResource(
                        if (choice == KeepDictations.NEVER) R.string.settings_clear_title else R.string.settings_clear_older_title,
                    ),
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                Text(
                    stringResource(R.string.settings_clear_older_body),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.secondary,
                )
            },
            confirmButton = {
                DangerButton(
                    text = stringResource(
                        if (choice == KeepDictations.NEVER) R.string.settings_clear_all else R.string.action_delete,
                    ),
                    onClick = {
                        askedKeeping = null
                        settings.setKeepDictations(choice)
                        dictation.applyRetention()
                    },
                )
            },
            dismissButton = {
                QuietButton(text = stringResource(R.string.action_cancel), onClick = { askedKeeping = null })
            },
        )
    }

    if (confirmClearTakes) {
        AlertDialog(
            onDismissRequest = { confirmClearTakes = false },
            containerColor = palette.raised,
            title = {
                Text(
                    labelResource(R.string.settings_clear_title),
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                Text(
                    stringResource(R.string.settings_clear_body),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.secondary,
                )
            },
            confirmButton = {
                DangerButton(
                    text = stringResource(R.string.settings_clear_all),
                    onClick = {
                        confirmClearTakes = false
                        dictation.clearAllTakes()
                    },
                )
            },
            dismissButton = {
                QuietButton(text = stringResource(R.string.action_cancel), onClick = { confirmClearTakes = false })
            },
        )
    }

    if (confirmResetVoiceLock) {
        AlertDialog(
            onDismissRequest = { confirmResetVoiceLock = false },
            containerColor = palette.raised,
            title = {
                Text(
                    labelResource(R.string.settings_voice_lock_reset_title),
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                Text(
                    stringResource(R.string.settings_voice_lock_reset_body),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.secondary,
                )
            },
            confirmButton = {
                DangerButton(
                    text = stringResource(R.string.settings_voice_lock_reset),
                    onClick = {
                        confirmResetVoiceLock = false
                        dictation.resetVoiceLockProfile()
                    },
                )
            },
            dismissButton = {
                QuietButton(text = stringResource(R.string.action_cancel), onClick = { confirmResetVoiceLock = false })
            },
        )
    }

    if (confirmRemoveModel) {
        AlertDialog(
            onDismissRequest = { confirmRemoveModel = false },
            containerColor = palette.raised,
            title = {
                Text(
                    labelResource(R.string.settings_remove_model_title),
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                Text(
                    stringResource(R.string.settings_remove_model_body, megabytes),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.secondary,
                )
            },
            confirmButton = {
                DangerButton(
                    text = stringResource(R.string.action_remove),
                    onClick = {
                        confirmRemoveModel = false
                        modelSetup.removeModel()
                        onBack()
                    },
                )
            },
            dismissButton = {
                QuietButton(text = stringResource(R.string.action_cancel), onClick = { confirmRemoveModel = false })
            },
        )
    }
}

@Composable
@ReadOnlyComposable
private fun modelName(manifest: ModelManifest): String =
    "${stringResource(R.string.settings_section_model)} ${isolated(manifest.version)}"

@Composable
private fun SectionHeader(@StringRes title: Int) {
    val palette = BauspielPaletteCurrent
    Text(
        text = labelResource(title),
        style = Bauspiel.Typography.label.textStyle(),
        color = palette.secondary,
        modifier = Modifier.padding(start = ROW_EDGE, end = ROW_EDGE, top = 24.dp, bottom = 8.dp),
    )
}

private val ROW_EDGE = 16.dp

/** Rows of one subject on one block, with a line between every two. */
@Composable
private fun SettingsCard(rows: @Composable () -> Unit) {
    val palette = BauspielPaletteCurrent
    val shape = RoundedCornerShape(Bauspiel.Radius.pane)
    var lines by remember { mutableStateOf(emptyList<Int>()) }
    Layout(
        content = rows,
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(palette.sheet)
            .border(1.dp, palette.hairline, shape)
            .drawWithContent {
                drawContent()
                for (y in lines) drawLine(palette.hairline, Offset(0f, y.toFloat()), Offset(size.width, y.toFloat()), 1.dp.toPx())
            },
    ) { measurables, constraints ->
        val placed = measurables.map { it.measure(constraints.copy(minHeight = 0)) }
        val ends = placed.runningFold(0) { y, row -> y + row.height }
        lines = ends.subList(1, maxOf(1, ends.size - 1))
        layout(constraints.maxWidth, ends.last()) {
            placed.forEachIndexed { index, row -> row.placeRelative(0, ends[index]) }
        }
    }
}

@Composable
private fun RowScope.RowText(title: String, note: String) {
    val palette = BauspielPaletteCurrent
    Column(verticalArrangement = Arrangement.spacedBy(2.dp), modifier = Modifier.weight(1f)) {
        WholeWords(text = title, style = Bauspiel.Typography.body.textStyle(), color = palette.ink)
        Text(text = note, style = Bauspiel.Typography.note.textStyle(), color = palette.secondary)
    }
}

@Composable
private fun DeleteRow(title: String, onClick: () -> Unit) {
    Text(
        text = title,
        style = Bauspiel.Typography.body.textStyle(),
        color = BauspielPaletteCurrent.danger,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = ROW_EDGE, vertical = 14.dp),
    )
}

@Composable
private fun Chevron() {
    Icon(
        painter = painterResource(R.drawable.bs_ic_forward_16),
        contentDescription = null,
        tint = BauspielPaletteCurrent.secondary,
        modifier = Modifier.size(16.dp),
    )
}

@Composable
private fun ToggleRow(
    title: String,
    note: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .toggleable(value = checked, role = Role.Switch, onValueChange = onCheckedChange)
            .padding(horizontal = ROW_EDGE, vertical = 12.dp),
    ) {
        RowText(title, note)
        BauspielSwitch(checked = checked)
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
            .padding(horizontal = ROW_EDGE, vertical = 14.dp),
    ) {
        Beside(
            modifier = Modifier.weight(1f).padding(end = 8.dp),
            words = {
                WholeWords(title, style = Bauspiel.Typography.body.textStyle(), color = palette.ink)
            },
        ) {
            if (trailing != null) {
                Text(text = trailing, style = Bauspiel.Typography.meta.textStyle(), color = palette.secondary)
            }
        }
        Chevron()
    }
}

@StringRes
private fun keepDictationsLabel(option: KeepDictations): Int = when (option) {
    KeepDictations.FOREVER -> R.string.keep_forever
    KeepDictations.DAYS_30 -> R.string.keep_30d
    KeepDictations.DAYS_7 -> R.string.keep_7d
    KeepDictations.HOURS_24 -> R.string.keep_24h
    KeepDictations.NEVER -> R.string.keep_never
}

@Composable
private fun <T> ChoiceRow(
    title: Int,
    options: List<T>,
    label: (T) -> Int,
    selected: T,
    onSelect: (T) -> Unit,
) {
    val palette = BauspielPaletteCurrent
    var expanded by remember { mutableStateOf(false) }
    Box(modifier = Modifier.fillMaxWidth()) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .clickable { expanded = true }
                .padding(horizontal = ROW_EDGE, vertical = 14.dp),
        ) {
            Beside(
                modifier = Modifier.weight(1f).padding(end = 8.dp),
                words = {
                    Text(
                        text = stringResource(title),
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                },
            ) {
                Text(
                    text = stringResource(label(selected)),
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.secondary,
                )
            }
            Chevron()
        }
        // It opens under the value it changes. Anchor and menu are equally wide, so both edges agree.
        val width = 220.dp * LocalDensity.current.fontScale.coerceIn(1f, 1.3f)
        Box(Modifier.align(Alignment.BottomEnd).padding(end = ROW_EDGE / 2).width(width)) {
            Menu(expanded = expanded, onDismiss = { expanded = false }, modifier = Modifier.width(width)) {
                options.forEach { option ->
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = stringResource(label(option)),
                                style = Bauspiel.Typography.body.textStyle(),
                                color = palette.ink,
                            )
                        },
                        trailingIcon = if (option == selected) {
                            { Icon(painterResource(R.drawable.bs_il_check), null, tint = palette.ink, modifier = Modifier.size(Bauspiel.Size.icon)) }
                        } else {
                            null
                        },
                        modifier = Modifier.semantics { this.selected = option == selected },
                        onClick = {
                            expanded = false
                            onSelect(option)
                        },
                    )
                }
            }
        }
    }
}
