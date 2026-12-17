package com.waiwai.openramble.model

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class SettingsState(
    val onboardingCompleted: Boolean = false,
    val firstRunStep: String? = null,
    val autoCopy: Boolean = true,
    val proseMode: Boolean = true,
    val spokenCorrections: Boolean = true,
    val includeStarterDictionary: Boolean = true,
    val voiceLockEnabled: Boolean = false,
    val showRecentDictationsOnKeyboard: Boolean = false,
    val blockScreenshots: Boolean = false,
    val maxTakesLimit: Int = 0, // 0 = keep all
)

class AppSettings(context: Context) {
    private val prefs = context.getSharedPreferences("openramble_settings", Context.MODE_PRIVATE)

    private val _state = MutableStateFlow(read())
    val state: StateFlow<SettingsState> = _state.asStateFlow()

    private fun read(): SettingsState = SettingsState(
        onboardingCompleted = prefs.getBoolean(KEY_ONBOARDING, false),
        firstRunStep = prefs.getString(KEY_FIRST_RUN_STEP, null),
        autoCopy = prefs.getBoolean(KEY_AUTO_COPY, true),
        proseMode = prefs.getBoolean(KEY_PROSE_MODE, true),
        spokenCorrections = prefs.getBoolean(KEY_SPOKEN_CORRECTIONS, true),
        includeStarterDictionary = prefs.getBoolean(KEY_STARTER_DICT, true),
        voiceLockEnabled = prefs.getBoolean(KEY_VOICE_LOCK, false),
        showRecentDictationsOnKeyboard = prefs.getBoolean(KEY_KEYBOARD_RECENT, false),
        blockScreenshots = prefs.getBoolean(KEY_BLOCK_SCREENSHOTS, false),
        maxTakesLimit = prefs.getInt(KEY_MAX_TAKES, 0),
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

    fun setShowRecentDictationsOnKeyboard(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_KEYBOARD_RECENT, enabled).apply()
        it.copy(showRecentDictationsOnKeyboard = enabled)
    }

    fun setBlockScreenshots(enabled: Boolean) = update {
        prefs.edit().putBoolean(KEY_BLOCK_SCREENSHOTS, enabled).apply()
        it.copy(blockScreenshots = enabled)
    }

    fun setMaxTakesLimit(limit: Int) = update {
        prefs.edit().putInt(KEY_MAX_TAKES, limit).apply()
        it.copy(maxTakesLimit = limit)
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
        private const val KEY_KEYBOARD_RECENT = "show_recent_dictations_on_keyboard"
        private const val KEY_BLOCK_SCREENSHOTS = "block_screenshots"
        private const val KEY_MAX_TAKES = "max_takes_limit"
    }
}
