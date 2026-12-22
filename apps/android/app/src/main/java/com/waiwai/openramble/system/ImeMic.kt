package com.waiwai.openramble.system

import com.waiwai.openramble.model.DictationUiState

/** What the keyboard's microphone key stands for. A recording begun in the app is not the keyboard's to end. */
internal enum class ImeMic {
    READY,
    LISTENING,
    APP_PAUSED,
    APP_RECORDING,
    WRITING,
    NEEDS_MODEL,
    NEEDS_MICROPHONE;

    companion object {
        fun of(ui: DictationUiState, modelReady: Boolean, micAllowed: Boolean): ImeMic = when {
            ui.isRecording && ui.fromKeyboard -> LISTENING
            ui.isRecording -> if (ui.paused) APP_PAUSED else APP_RECORDING
            ui.isTranscribing -> WRITING
            !modelReady -> NEEDS_MODEL
            !micAllowed -> NEEDS_MICROPHONE
            else -> READY
        }
    }
}
