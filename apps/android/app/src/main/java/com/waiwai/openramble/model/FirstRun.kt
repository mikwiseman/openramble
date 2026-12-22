package com.waiwai.openramble.model

import androidx.annotation.StringRes
import com.waiwai.openramble.R

/**
 * Three-screen first run on Android (`HANDOFF.md` §8):
 * 1. WELCOME    — what Ramble is; "Get started" starts both downloads (speaker weights first).
 * 2. YOUR_VOICE — teaches Voice Lock (skippable with "Not now") while the speech model downloads.
 * 3. TRY_IT     — real dictation with inline download progress if waiting, Guide link, and "Done".
 */
enum class FirstRunStep {
    WELCOME,
    YOUR_VOICE,
    TRY_IT,
    ;

    val next: FirstRunStep? get() = entries.getOrNull(ordinal + 1)
    val previous: FirstRunStep? get() = entries.getOrNull(ordinal - 1)

    /** Counted from one, as "Step 2 of 3" says it. */
    val number: Int get() = ordinal + 1

    /**
     * Welcome's button starts both downloads (speaker weights first, then speech model)
     * when the speech model is absent or failed.
     */
    fun downloadsOnContinue(model: ModelPhase): Boolean =
        this == WELCOME && (model is ModelPhase.Absent || model is ModelPhase.Failed)

    companion object {
        val count: Int get() = entries.size

        fun parse(name: String?): FirstRunStep? =
            name?.let { raw -> entries.firstOrNull { it.name == raw } }

        /**
         * Resumes on the exact saved screen across a relaunch; defaults to WELCOME.
         */
        fun first(microphoneGranted: Boolean = false, savedStep: FirstRunStep? = null): FirstRunStep =
            savedStep ?: if (microphoneGranted) YOUR_VOICE else WELCOME
    }
}

object FirstRun {
    /**
     * A fresh install, or a first run already in progress. Someone who dictated
     * before first run existed has takes and no saved step, and is not sent back.
     * Once first run starts, making a trial dictation does not silently end it.
     */
    fun isDue(completed: Boolean, hasTakes: Boolean, savedStep: FirstRunStep? = null): Boolean =
        !completed && (savedStep != null || !hasTakes)

    /**
     * Android may freeze the app while the person is in Settings and drop an
     * active download, or the person went there to make room. Pick up where it
     * stopped upon returning.
     */
    fun resumesDownloadOnReturn(step: FirstRunStep, model: ModelPhase): Boolean =
        step != FirstRunStep.WELCOME &&
            model is ModelPhase.Failed && model.reason != ModelFailure.DAMAGED
}

/** Where the person's keyboard stands with Ramble keyboard. */
enum class KeyboardState {
    OFF,
    ENABLED,
    CHOSEN,
    ;

    companion object {
        fun of(enabledIds: List<String>, currentId: String?, packageName: String): KeyboardState {
            fun ours(id: String?) = id?.substringBefore('/') == packageName
            return when {
                ours(currentId) -> CHOSEN
                enabledIds.any(::ours) -> ENABLED
                else -> OFF
            }
        }
    }
}

/** What the first run knows right now. */
data class FirstRunConditions(
    val microphoneGranted: Boolean = false,
    val model: ModelPhase = ModelPhase.Absent,
    val isDictationBusy: Boolean = false,
    val trialDone: Boolean = false,
    val isReplay: Boolean = false,
)

/** Navigation rules: only an active dictation temporarily blocks stepping. */
object FirstRunGate {
    fun canAdvance(step: FirstRunStep, conditions: FirstRunConditions): Boolean =
        !conditions.isDictationBusy

    @StringRes
    fun deadButtonReason(step: FirstRunStep, conditions: FirstRunConditions): Int? =
        if (conditions.isDictationBusy) R.string.first_run_reason_busy else null

    fun canJump(from: FirstRunStep, to: FirstRunStep, conditions: FirstRunConditions): Boolean =
        !conditions.isDictationBusy && to != from
}

enum class TrialState {
    WAITING,
    LISTENING,
    WRITING,
    WRITTEN,
    NOTHING_HEARD,
    NOT_WRITTEN,
}

/** What the try-out area shows: the state of the first dictation, and its words. */
data class Trial(val state: TrialState, val text: String = "") {
    val succeeded: Boolean get() = state == TrialState.WRITTEN

    companion object {
        fun of(isRecording: Boolean, takes: List<Take>, before: Set<String>): Trial {
            if (isRecording) return Trial(TrialState.LISTENING)
            val take = takes.firstOrNull { it.id !in before } ?: return Trial(TrialState.WAITING)
            return when (take.state) {
                TakeState.WRITING -> Trial(TrialState.WRITING)
                TakeState.WRITTEN ->
                    if (take.hasWords) Trial(TrialState.WRITTEN, take.text) else Trial(TrialState.NOTHING_HEARD)
                TakeState.SILENT -> Trial(TrialState.NOTHING_HEARD)
                TakeState.FAILED -> Trial(TrialState.NOT_WRITTEN)
            }
        }
    }
}
