package com.waiwai.openramble.ui.screens

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.BuildConfig
import com.waiwai.openramble.R
import com.waiwai.openramble.model.AppSettings
import com.waiwai.openramble.model.DictationController
import com.waiwai.openramble.model.DownloadPace
import com.waiwai.openramble.model.Appearance
import com.waiwai.openramble.model.KeepDictations
import com.waiwai.openramble.model.ModelPhase
import com.waiwai.openramble.model.ModelSetup
import com.waiwai.openramble.model.ToneStyle
import com.waiwai.openramble.model.VaultMode
import com.waiwai.openramble.system.AppLanguage
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.BauspielSwitch
import com.waiwai.openramble.ui.components.DangerButton
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SoftButton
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
    onOpenLanguage: () -> Unit,
    onOpenGuide: () -> Unit,
    onOpenVoiceLockTeaching: (Boolean) -> Unit,
    onReplayWalkthrough: () -> Unit,
    onOpenLicenses: () -> Unit,
    onOpenStats: () -> Unit = {},
    onPickVaultFolder: () -> Unit = {},
    onExportContinuityPack: () -> Unit = {},
    onImportContinuityPack: () -> Unit = {},
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val state by settings.state.collectAsState()
    val words by dictation.wordBook.entries.collectAsState()
    val snippets by dictation.wordBook.snippets.collectAsState()
    val takes by dictation.store.takes.collectAsState()
    val ui by dictation.ui.collectAsState()
    val voiceLockProfile by dictation.voiceLockProfile.collectAsState()
    val voiceLockProfiles by dictation.voiceLockProfiles.collectAsState()
    val speakerDownloading by modelSetup.speakerDownloading.collectAsState()
    val activeManifest by modelSetup.activeManifest.collectAsState()
    val upgradeAvailable by modelSetup.upgradeAvailable.collectAsState()
    val upgradePhase by modelSetup.upgradePhase.collectAsState()
    val ghostActive by dictation.ghostMode.isActive.collectAsState()
    val rambleStats by dictation.statsStore.stats.collectAsState()

    var confirmClearTakes by rememberSaveable { mutableStateOf(false) }
    var confirmRemoveModel by rememberSaveable { mutableStateOf(false) }
    var confirmResetVoiceLock by rememberSaveable { mutableStateOf(false) }
    val megabytes = DownloadPace.megabytes(activeManifest.totalBytes + modelSetup.speakerByteCount)
    val upgradeMegabytes = DownloadPace.megabytes(modelSetup.manifest.totalBytes)

    KeepScreenOn(upgradePhase is ModelPhase.Downloading || upgradePhase is ModelPhase.Verifying)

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
                iconRes = R.drawable.bs_il_back,
                contentDesc = stringResource(R.string.action_back),
                onClick = onBack,
            )
            Text(
                text = labelResource(R.string.settings_title),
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
            // Top card: Voice Lock (first, opaque tonal card matching mockup)
            val activeMicProfile = dictation.voiceLock.profileForDevice(dictation.activeInputDeviceUid)
            val activeMicReady = activeMicProfile?.isReady == true
            val hasOtherMicOnly = activeMicProfile == null && voiceLockProfiles.isNotEmpty()
            val micDisplayName = dictation.activeInputDeviceName ?: stringResource(R.string.teach_phone_mic)
            val voiceLockStatus = when {
                speakerDownloading -> stringResource(R.string.settings_voice_lock_getting_ready)
                !dictation.voiceLockModelReady -> null
                hasOtherMicOnly -> stringResource(R.string.teach_title)
                // The row above already carries the Voice Lock note; repeating it
                // under the divider said the same sentence twice.
                !state.voiceLockEnabled -> null
                activeMicReady -> stringResource(R.string.settings_voice_lock_active_mic, micDisplayName)
                else -> {
                    val learned = (activeMicProfile?.enrolledSeconds ?: 0.0)
                        .coerceIn(0.0, 12.0)
                        .toInt()
                    stringResource(R.string.settings_voice_lock_learning, learned)
                }
            }

            Spacer(Modifier.height(6.dp))
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(20.dp))
                    .background(palette.soft)
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .toggleable(
                            value = state.voiceLockEnabled,
                            role = Role.Switch,
                            onValueChange = { settings.setVoiceLockEnabled(it) },
                        )
                        .padding(vertical = 8.dp),
                ) {
                    Icon(
                        painter = painterResource(R.drawable.bs_ic_voice_lock),
                        contentDescription = null,
                        tint = palette.ink,
                        modifier = Modifier.size(22.dp),
                    )
                    Column(
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                        modifier = Modifier.weight(1f),
                    ) {
                        Text(
                            text = stringResource(R.string.settings_voice_lock),
                            style = Bauspiel.Typography.label.textStyle(),
                            color = palette.ink,
                        )
                        Text(
                            text = stringResource(R.string.settings_voice_lock_note),
                            style = Bauspiel.Typography.note.textStyle(),
                            color = palette.grey,
                        )
                    }
                    BauspielSwitch(checked = state.voiceLockEnabled)
                }
                HorizontalDivider(thickness = 1.dp, color = palette.divider)
                if (voiceLockStatus != null) {
                    Text(
                        text = voiceLockStatus,
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                        modifier = Modifier.padding(vertical = 10.dp),
                    )
                } else {
                    Spacer(Modifier.height(10.dp))
                }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.padding(bottom = 6.dp),
                ) {
                    if (dictation.voiceLockModelReady) {
                        SoftButton(
                            text = stringResource(
                                if (activeMicReady) R.string.settings_voice_lock_teach_again else R.string.settings_voice_lock_teach,
                            ),
                            onClick = { onOpenVoiceLockTeaching(activeMicReady) },
                        )
                    } else if (!speakerDownloading) {
                        SoftButton(
                            text = stringResource(R.string.action_download),
                            onClick = { modelSetup.downloadSpeakerModel() },
                        )
                    }
                    if (voiceLockProfile != null) {
                        QuietButton(
                            text = stringResource(R.string.settings_voice_lock_reset),
                            onClick = { confirmResetVoiceLock = true },
                        )
                    }
                }
            }

            // Dictation
            SectionHeader(R.string.settings_section_dictation)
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
            NavRow(
                title = stringResource(R.string.words_title),
                trailing = "${words.size + snippets.size}",
                onClick = onOpenWords,
            )
            ToggleRow(
                title = stringResource(R.string.settings_paragraphs),
                note = stringResource(R.string.settings_paragraphs_note),
                checked = state.proseMode,
                onCheckedChange = { settings.setProseMode(it) },
            )
            ToggleRow(
                title = stringResource(R.string.settings_corrections),
                note = stringResource(R.string.settings_corrections_note),
                checked = state.spokenCorrections,
                onCheckedChange = { settings.setSpokenCorrections(it) },
            )
            ToggleRow(
                title = stringResource(R.string.settings_starter),
                note = stringResource(R.string.settings_starter_note),
                checked = state.includeStarterDictionary,
                onCheckedChange = { settings.setIncludeStarterDictionary(it) },
            )
            // #5 True Whisper Mode toggle.
            ToggleRow(
                title = "Whisper mode",
                note = "Boost hushed speech with adaptive soft-limited gain",
                checked = state.whisperMode,
                onCheckedChange = { settings.setWhisperMode(it) },
            )
            // #13 Deterministic style default (also 1-tap toggleable on Voice Keyboard).
            TextChoiceRow(
                title = "Writing style",
                options = ToneStyle.pillChoices,
                label = { it.pillLabel },
                selected = if (state.toneStyle in ToneStyle.pillChoices) state.toneStyle else ToneStyle.AUTO,
                onSelect = { settings.setToneStyle(it) },
            )

            // Keyboard
            HorizontalDivider(thickness = 1.dp, color = palette.divider)
            SectionHeader(R.string.settings_section_keyboard)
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
                    painter = painterResource(R.drawable.bs_il_key),
                    contentDescription = null,
                    tint = palette.ink,
                    modifier = Modifier.size(20.dp),
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.settings_keyboard_name),
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                    Text(
                        text = stringResource(
                            if (imeEnabled) R.string.settings_keyboard_on else R.string.settings_keyboard_off,
                        ),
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
                    text = stringResource(R.string.settings_switch_keyboard),
                    onClick = { imm?.showInputMethodPicker() },
                    modifier = Modifier.padding(bottom = 8.dp),
                )
            }
            ToggleRow(
                title = stringResource(R.string.settings_keyboard_recent),
                note = stringResource(R.string.settings_keyboard_recent_note),
                checked = state.showRecentDictationsOnKeyboard,
                onCheckedChange = { settings.setShowRecentDictationsOnKeyboard(it) },
            )

            // Speech model
            HorizontalDivider(thickness = 1.dp, color = palette.divider)
            SectionHeader(R.string.settings_section_model)
            Column(
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.padding(vertical = 10.dp),
            ) {
                Text(
                    text = stringResource(
                        R.string.model_name_and_size,
                        isolated(activeManifest.displayName),
                        megabytes,
                    ),
                    style = Bauspiel.Typography.body.textStyle(),
                    color = palette.ink,
                )
                Text(
                    text = stringResource(R.string.settings_model_offline),
                    style = Bauspiel.Typography.meta.textStyle(),
                    color = palette.grey,
                )
                if (upgradeAvailable) {
                    Spacer(Modifier.height(6.dp))
                    Text(
                        text = stringResource(
                            R.string.model_name_and_size,
                            isolated(modelSetup.manifest.displayName),
                            upgradeMegabytes,
                        ),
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
                Spacer(Modifier.height(4.dp))
                QuietButton(
                    text = stringResource(R.string.settings_remove_model),
                    onClick = { confirmRemoveModel = true },
                )
            }

            // Privacy
            HorizontalDivider(thickness = 1.dp, color = palette.divider)
            SectionHeader(R.string.settings_section_privacy)
            // #23 Ghost Mode: RAM-only zero-trace session toggle.
            ToggleRow(
                title = "Ghost mode (RAM only)",
                note = "0 bytes written to history, Markdown vault, or stats",
                checked = ghostActive,
                onCheckedChange = { dictation.ghostMode.setActive(it) },
            )
            ToggleRow(
                title = stringResource(R.string.settings_cover_history),
                note = stringResource(R.string.settings_cover_history_note),
                checked = state.coverHistoryText,
                onCheckedChange = { settings.setCoverHistoryText(it) },
            )
            ChoiceRow(
                title = R.string.settings_keep_dictations,
                options = KeepDictations.entries,
                label = ::keepDictationsLabel,
                selected = state.keepDictations,
                onSelect = { retention ->
                    settings.setKeepDictations(retention)
                    dictation.applyRetention()
                },
            )
            ToggleRow(
                title = stringResource(R.string.settings_block_screenshots),
                note = stringResource(R.string.settings_block_screenshots_note),
                checked = state.blockScreenshots,
                onCheckedChange = { settings.setBlockScreenshots(it) },
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 10.dp),
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = pluralStringResource(R.plurals.settings_takes_saved, takes.size, takes.size),
                        style = Bauspiel.Typography.body.textStyle(),
                        color = palette.ink,
                    )
                    Text(
                        text = stringResource(R.string.settings_backup_note),
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                    )
                }
                if (takes.isNotEmpty()) {
                    QuietButton(
                        text = stringResource(R.string.settings_clear_all),
                        onClick = { confirmClearTakes = true },
                    )
                }
            }

            // #10, #11, #20 Local vault, Continuity Pack & Bauspiel Stats
            HorizontalDivider(thickness = 1.dp, color = palette.divider)
            Text(
                text = "LOCAL VAULT & CONTINUITY",
                style = Bauspiel.Typography.smallLabel.textStyle(),
                color = palette.grey,
                modifier = Modifier.padding(top = 18.dp, bottom = 6.dp),
            )
            NavRow(
                title = "Bauspiel stats card",
                trailing = "${rambleStats.totalWords} words",
                onClick = onOpenStats,
            )
            NavRow(
                title = "Markdown / Obsidian vault folder",
                trailing = if (state.vaultTreeUri != null) "Selected" else "Choose",
                onClick = onPickVaultFolder,
            )
            if (state.vaultTreeUri != null) {
                ToggleRow(
                    title = "Auto-drop new takes to vault",
                    note = "Skipped automatically in Ghost mode",
                    checked = state.vaultAutoDropEnabled,
                    onCheckedChange = { settings.setVaultAutoDropEnabled(it) },
                )
                TextChoiceRow(
                    title = "Vault layout",
                    options = VaultMode.entries,
                    label = { it.label },
                    selected = state.vaultMode,
                    onSelect = { settings.setVaultMode(it) },
                )
            }
            NavRow(
                title = "Export .ramblepack",
                trailing = "Offline",
                onClick = onExportContinuityPack,
            )
            NavRow(
                title = "Import .ramblepack",
                trailing = "Verify",
                onClick = onImportContinuityPack,
            )

            // About
            HorizontalDivider(thickness = 1.dp, color = palette.divider)
            SectionHeader(R.string.settings_section_about)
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
                trailing = AppLanguage.name(AppLanguage.current(context)),
                onClick = onOpenLanguage,
            )
            NavRow(title = stringResource(R.string.guide_title), onClick = onOpenGuide)
            NavRow(title = stringResource(R.string.settings_walkthrough), onClick = onReplayWalkthrough)
            NavRow(
                title = stringResource(R.string.settings_privacy_policy),
                onClick = {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/mikwiseman/openramble#privacy"))
                    runCatching { context.startActivity(intent) }
                },
            )
            NavRow(title = stringResource(R.string.settings_licences), onClick = onOpenLicenses)

            Spacer(Modifier.height(16.dp))
            Text(
                text = isolated("${stringResource(R.string.app_name)} ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})"),
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
                modifier = Modifier.padding(bottom = 32.dp),
            )
        }
    }

    if (confirmClearTakes) {
        AlertDialog(
            onDismissRequest = { confirmClearTakes = false },
            containerColor = palette.card,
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
                    color = palette.grey,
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
            containerColor = palette.card,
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
                    color = palette.grey,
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
            containerColor = palette.card,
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
                    color = palette.grey,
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
private fun SectionHeader(@StringRes title: Int) {
    val palette = BauspielPaletteCurrent
    Text(
        text = labelResource(title),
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
            .toggleable(value = checked, role = Role.Switch, onValueChange = onCheckedChange)
            .padding(vertical = 10.dp),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, style = Bauspiel.Typography.body.textStyle(), color = palette.ink)
            Text(text = note, style = Bauspiel.Typography.note.textStyle(), color = palette.grey)
        }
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
                .padding(vertical = 12.dp),
        ) {
            Text(
                text = stringResource(title),
                style = Bauspiel.Typography.body.textStyle(),
                color = palette.ink,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = stringResource(label(selected)),
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
                modifier = Modifier.padding(end = 8.dp),
            )
            Icon(
                painter = painterResource(R.drawable.bs_ic_forward_16),
                contentDescription = null,
                tint = palette.grey,
                modifier = Modifier.size(16.dp),
            )
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            shape = RoundedCornerShape(Bauspiel.Radius.pane),
            containerColor = palette.card,
        ) {
            options.forEach { option ->
                DropdownMenuItem(
                    text = {
                        Text(
                            text = stringResource(label(option)),
                            style = Bauspiel.Typography.body.textStyle(),
                            color = palette.ink,
                        )
                    },
                    onClick = {
                        expanded = false
                        onSelect(option)
                    },
                )
            }
        }
    }
}

@Composable
private fun <T> TextChoiceRow(
    title: String,
    options: List<T>,
    label: (T) -> String,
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
                .padding(vertical = 12.dp),
        ) {
            Text(
                text = title,
                style = Bauspiel.Typography.body.textStyle(),
                color = palette.ink,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = label(selected),
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
                modifier = Modifier.padding(end = 8.dp),
            )
            Icon(
                painter = painterResource(R.drawable.bs_ic_forward_16),
                contentDescription = null,
                tint = palette.grey,
                modifier = Modifier.size(16.dp),
            )
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            shape = RoundedCornerShape(Bauspiel.Radius.pane),
            containerColor = palette.card,
        ) {
            options.forEach { option ->
                DropdownMenuItem(
                    text = {
                        Text(
                            text = label(option),
                            style = Bauspiel.Typography.body.textStyle(),
                            color = palette.ink,
                        )
                    },
                    onClick = {
                        expanded = false
                        onSelect(option)
                    },
                )
            }
        }
    }
}
