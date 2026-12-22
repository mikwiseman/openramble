package com.waiwai.openramble.model

/** The one thing the page shows above the record button. */
enum class StageContent {
    PAUSED,
    LISTENING,
    HISTORY,
    RESULT,
    WRITING,
    EMPTY;

    companion object {
        /** With "Never" ([keeps] is off) the words stand on the page itself, and the list holds only what still needs the person. */
        fun of(ui: DictationUiState, keeps: Boolean, hasTakes: Boolean, coversText: Boolean): StageContent = when {
            ui.paused -> PAUSED
            ui.isRecording -> LISTENING
            keeps && hasTakes -> HISTORY
            ui.stageResult != null && !coversText -> RESULT
            ui.isTranscribing -> WRITING
            hasTakes -> HISTORY
            else -> EMPTY
        }
    }
}

/** What Walk Mode may say of itself. */
enum class WalkState {
    OFF,
    ON,
    MUTED;

    companion object {
        fun of(ui: DictationUiState): WalkState = when {
            !ui.isRecording -> OFF
            ui.paused -> MUTED
            else -> ON
        }
    }
}
