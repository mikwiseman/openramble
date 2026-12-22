package com.waiwai.openramble.model

/** The one thing the Dictate page shows above the record button. */
enum class StageContent {
    PAUSED,
    LISTENING,
    GHOST,
    HISTORY,
    RESULT,
    WRITING,
    EMPTY;

    companion object {
        /** A Ghost take is written nowhere else, so its words come before History. */
        fun of(ui: DictationUiState, showsHistory: Boolean, coversText: Boolean): StageContent = when {
            ui.paused -> PAUSED
            ui.isRecording -> LISTENING
            ui.ghostResults.isNotEmpty() || ui.ghostWritingIds.isNotEmpty() -> GHOST
            showsHistory -> HISTORY
            ui.stageResult != null && !coversText -> RESULT
            ui.isTranscribing -> WRITING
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
