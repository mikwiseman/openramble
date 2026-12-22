package com.waiwai.openramble.model

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

enum class KeepDictations(val key: String, val maxAgeMs: Long?) {
    FOREVER("forever", null),
    DAYS_30("30d", 30L * 86_400_000L),
    DAYS_7("7d", 7L * 86_400_000L),
    HOURS_24("24h", 86_400_000L),
    NEVER("never", 0L);

    companion object {
        fun fromKey(raw: String?): KeepDictations =
            entries.firstOrNull { it.key == raw } ?: FOREVER
    }
}

enum class Appearance { SYSTEM, LIGHT, DARK }

data class SettingsState(
    val appearance: Appearance = Appearance.SYSTEM,
    val onboardingCompleted: Boolean = false,
    val firstRunStep: String? = null,
    val autoCopy: Boolean = true,
    val proseMode: Boolean = true,
    val spokenCorrections: Boolean = true,
    val includeStarterDictionary: Boolean = true,
    val voiceLockEnabled: Boolean = false,
    val notifyWhenVoiceLeftOut: Boolean = true,
    val showRecentDictationsOnKeyboard: Boolean = false,
    val coverHistoryText: Boolean = false,
    val showWordsWhileTalking: Boolean = true,
    val keepDictations: KeepDictations = KeepDictations.FOREVER,
    val historyMigrationNoteDismissed: Boolean = false,
    val historyCoverNoteDismissed: Boolean = false,
    val keyboardCardDismissed: Boolean = false,
    val blockScreenshots: Boolean = false,
    val maxTakesLimit: Int = 0, // 0 = keep all
    val toneStyle: ToneStyle = ToneStyle.AUTO,
    val whisperMode: Boolean = false,
    val vaultTreeUri: String? = null,
    val vaultMode: VaultMode = VaultMode.ONE_FILE_PER_TAKE,
    val vaultAutoDropEnabled: Boolean = false,
    val ghostMode: Boolean = false,
)

class AppSettings(context: Context) {
    private val prefs = context.getSharedPreferences("openramble_settings", Context.MODE_PRIVATE)

    private val _state = MutableStateFlow(read())
    val state: StateFlow<SettingsState> = _state.asStateFlow()

    private fun read(): SettingsState = SettingsState(
        appearance = Appearance.entries.firstOrNull { it.name == prefs.getString(KEY_APPEARANCE, null) }
            ?: Appearance.SYSTEM,
        onboardingCompleted = prefs.getBoolean(KEY_ONBOARDING, false),
        firstRunStep = prefs.getString(KEY_FIRST_RUN_STEP, null),
        autoCopy = prefs.getBoolean(KEY_AUTO_COPY, true),
        proseMode = prefs.getBoolean(KEY_PROSE_MODE, true),
        spokenCorrections = prefs.getBoolean(KEY_SPOKEN_CORRECTIONS, true),
        includeStarterDictionary = prefs.getBoolean(KEY_STARTER_DICT, true),
        voiceLockEnabled = prefs.getBoolean(KEY_VOICE_LOCK, false),
        notifyWhenVoiceLeftOut = prefs.getBoolean(KEY_NOTIFY_VOICE_LEFT_OUT, true),
        showRecentDictationsOnKeyboard = prefs.getBoolean(KEY_KEYBOARD_RECENT, false),
        coverHistoryText = prefs.getBoolean(KEY_COVER_HISTORY, false),
        showWordsWhileTalking = prefs.getBoolean(KEY_SHOW_WORDS, true),
        keepDictations = KeepDictations.fromKey(prefs.getString(KEY_KEEP_DICTATIONS, null)),
        historyMigrationNoteDismissed = prefs.getBoolean(KEY_MIGRATION_NOTE_DISMISSED, false),
        historyCoverNoteDismissed = prefs.getBoolean(KEY_COVER_NOTE_DISMISSED, false),
        keyboardCardDismissed = prefs.getBoolean(KEY_KEYBOARD_CARD_DISMISSED, false),
        blockScreenshots = prefs.getBoolean(KEY_BLOCK_SCREENSHOTS, false),
        maxTakesLimit = prefs.getInt(KEY_MAX_TAKES, 0),
        toneStyle = ToneStyle.fromKey(prefs.getString(KEY_TONE_STYLE, null)),
        whisperMode = prefs.getBoolean(KEY_WHISPER_MODE, false),
        vaultTreeUri = prefs.getString(KEY_VAULT_TREE_URI, null),
        vaultMode = VaultMode.fromKey(prefs.getString(KEY_VAULT_MODE, null)),
        vaultAutoDropEnabled = prefs.getBoolean(KEY_VAULT_AUTO_DROP, false),
        ghostMode = prefs.getBoolean(KEY_GHOST_MODE, false),
    )

    fun setOnboardingCompleted(done: Boolean) = update {
        prefs.edit().putBoolean(KEY_ONBOARDING, done).apply()
        it.copy(onboardingCompleted = done)
    }

    fun setFirstRunStep(stepName: String?) = update {
        prefs.edit().apply {
            if (stepName == null) remove(KEY_FIRST_RUN_STEP) else putString(KEY_FIRST_RUN_STEP, stepName)
        }.apply()
        it.copy(firstRunStep = stepName)
    }

    fun setAppearance(value: Appearance) = update {
        prefs.edit().putString(KEY_APPEARANCE, value.name).apply()
        it.copy(appearance = value)
    }

    fun setAutoCopy(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_AUTO_COPY, enabled).apply()
        it.copy(autoCopy = enabled)
    }

    fun setProseMode(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_PROSE_MODE, enabled).apply()
        it.copy(proseMode = enabled)
    }

    fun setSpokenCorrections(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_SPOKEN_CORRECTIONS, enabled).apply()
        it.copy(spokenCorrections = enabled)
    }

    fun setIncludeStarterDictionary(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_STARTER_DICT, enabled).apply()
        it.copy(includeStarterDictionary = enabled)
    }

    fun setVoiceLockEnabled(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_VOICE_LOCK, enabled).apply()
        it.copy(voiceLockEnabled = enabled)
    }

    fun setNotifyWhenVoiceLeftOut(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_NOTIFY_VOICE_LEFT_OUT, enabled).apply()
        it.copy(notifyWhenVoiceLeftOut = enabled)
    }

    fun setShowRecentDictationsOnKeyboard(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_KEYBOARD_RECENT, enabled).apply()
        it.copy(showRecentDictationsOnKeyboard = enabled)
    }

    fun setCoverHistoryText(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_COVER_HISTORY, enabled).apply()
        it.copy(coverHistoryText = enabled)
    }

    fun setShowWordsWhileTalking(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_SHOW_WORDS, enabled).apply()
        it.copy(showWordsWhileTalking = enabled)
    }

    fun setKeepDictations(retention: KeepDictations) = update {
        prefs.edit().putString(KEY_KEEP_DICTATIONS, retention.key).apply()
        it.copy(keepDictations = retention)
    }

    fun dismissHistoryMigrationNote() = update {
        prefs.edit().putBoolean(KEY_MIGRATION_NOTE_DISMISSED, true).apply()
        it.copy(historyMigrationNoteDismissed = true)
    }

    fun dismissHistoryCoverNote() = update {
        prefs.edit().putBoolean(KEY_COVER_NOTE_DISMISSED, true).apply()
        it.copy(historyCoverNoteDismissed = true)
    }

    fun dismissKeyboardCard() = update {
        prefs.edit().putBoolean(KEY_KEYBOARD_CARD_DISMISSED, true).apply()
        it.copy(keyboardCardDismissed = true)
    }

    fun setBlockScreenshots(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_BLOCK_SCREENSHOTS, enabled).apply()
        it.copy(blockScreenshots = enabled)
    }

    fun setMaxTakesLimit(limit: Int) = update {
        prefs.edit().putInt(KEY_MAX_TAKES, limit).apply()
        it.copy(maxTakesLimit = limit)
    }

    fun setToneStyle(style: ToneStyle) = update {
        prefs.edit().putString(KEY_TONE_STYLE, style.key).apply()
        it.copy(toneStyle = style)
    }

    fun setWhisperMode(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_WHISPER_MODE, enabled).apply()
        it.copy(whisperMode = enabled)
    }

    fun setVaultTreeUri(uriString: String?) = update {
        prefs.edit().apply {
            if (uriString.isNullOrBlank()) remove(KEY_VAULT_TREE_URI) else putString(KEY_VAULT_TREE_URI, uriString)
        }.apply()
        it.copy(vaultTreeUri = uriString?.takeIf { s -> s.isNotBlank() })
    }

    fun setVaultMode(mode: VaultMode) = update {
        prefs.edit().putString(KEY_VAULT_MODE, mode.key).apply()
        it.copy(vaultMode = mode)
    }

    fun setVaultAutoDropEnabled(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_VAULT_AUTO_DROP, enabled).apply()
        it.copy(vaultAutoDropEnabled = enabled)
    }

    /** Set through [GhostModeController], which every part of the app asks. */
    fun setGhostMode(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_GHOST_MODE, enabled).apply()
        it.copy(ghostMode = enabled)
    }

    private fun update(block: (SettingsState) -> SettingsState) {
        _state.value = block(_state.value)
    }

    companion object {
        private const val KEY_ONBOARDING = "onboarding_completed"
        private const val KEY_FIRST_RUN_STEP = "first_run_step"
        private const val KEY_AUTO_COPY = "auto_copy"
        private const val KEY_PROSE_MODE = "prose_mode"
        private const val KEY_SPOKEN_CORRECTIONS = "spoken_corrections"
        private const val KEY_STARTER_DICT = "include_starter_dictionary"
        private const val KEY_VOICE_LOCK = "voice_lock_enabled"
        private const val KEY_NOTIFY_VOICE_LEFT_OUT = "notify_when_voice_left_out"
        private const val KEY_KEYBOARD_RECENT = "show_recent_dictations_on_keyboard"
        private const val KEY_COVER_HISTORY = "cover_history_text"
        private const val KEY_SHOW_WORDS = "show_words_while_talking"
        private const val KEY_APPEARANCE = "appearance"
        private const val KEY_KEEP_DICTATIONS = "keep_dictations"
        private const val KEY_MIGRATION_NOTE_DISMISSED = "history_migration_note_dismissed"
        private const val KEY_COVER_NOTE_DISMISSED = "history_cover_note_dismissed"
        private const val KEY_KEYBOARD_CARD_DISMISSED = "keyboard_card_dismissed"
        private const val KEY_BLOCK_SCREENSHOTS = "block_screenshots"
        private const val KEY_MAX_TAKES = "max_takes_limit"
        private const val KEY_TONE_STYLE = "tone_style"
        private const val KEY_WHISPER_MODE = "whisper_mode"
        private const val KEY_VAULT_TREE_URI = "vault_tree_uri"
        private const val KEY_VAULT_MODE = "vault_mode"
        private const val KEY_VAULT_AUTO_DROP = "vault_auto_drop_enabled"
        private const val KEY_GHOST_MODE = "ghost_mode"
    }
}
