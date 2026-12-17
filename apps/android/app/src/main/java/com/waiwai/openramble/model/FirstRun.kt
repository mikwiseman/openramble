package com.waiwai.openramble.model

import androidx.annotation.StringRes
import com.waiwai.openramble.R

/**
 * The first run and its replay from Settings, and the pure rules that move
 * between its screens. The Mac's first run is the design; this is its port.
 *
 * Six screens, one idea each: what the app does, what it needs (one question
 * at a time), the first real dictation, the keyboard that brings it to every
 * app, everything else it does, and what its four signs mean.
 */
enum class FirstRunStep {
    WELCOME,
    SETUP,
    TRY_IT,
    KEYBOARD,
    TOUR,
    READY,
    ;

    val next: FirstRunStep? get() = entries.getOrNull(ordinal + 1)
    val previous: FirstRunStep? get() = entries.getOrNull(ordinal - 1)

    /** Counted from one, as "Step 2 of 6" says it. */
    val number: Int get() = ordinal + 1

    /**
     * Welcome's button starts the model download when there is none, so it
     * runs underneath the setup questions instead of after them.
     */
    fun downloadsOnContinue(model: ModelPhase): Boolean =
        this == WELCOME && (model is ModelPhase.Absent || model is ModelPhase.Failed)

    companion object {
        val count: Int get() = entries.size

        fun parse(name: String?): FirstRunStep? =
            name?.let { raw -> entries.firstOrNull { it.name == raw } }

        /**
         * Where the first run opens. A persisted step resumes directly there;
         * otherwise a relaunch mid-setup resumes at setup instead of replaying
         * the welcome.
         */
        fun first(microphoneGranted: Boolean, savedStep: FirstRunStep? = null): FirstRunStep =
            savedStep ?: if (microphoneGranted) SETUP else WELCOME
    }
}

object FirstRun {
    /**
     * A fresh install, or a first run that is already in progress. Someone who
     * dictated before the first run existed has takes and no saved step, and is
     * not sent back through it. Once first run starts, making a trial take does
     * not end it silently on relaunch.
     */
    fun isDue(completed: Boolean, hasTakes: Boolean, savedStep: FirstRunStep? = null): Boolean =
        !completed && (savedStep != null || !hasTakes)

    /**
     * The download runs in the app, and Android freezes the app while the
     * person is in Settings, so the download drops. When they come back it
     * picks up where it stopped: they asked for it once, on the welcome.
     */
    fun resumesDownloadOnReturn(step: FirstRunStep, model: ModelPhase): Boolean =
        step != FirstRunStep.WELCOME &&
            model is ModelPhase.Failed && model.reason == ModelFailure.DOWNLOAD_STOPPED
}

/** Where the person's keyboard stands with OpenRamble Voice. */
enum class KeyboardState {
    OFF,
    ENABLED,
    CHOSEN,
    ;

    companion object {
        /**
         * Read from Android's own lists: the keyboards turned on, and the one
         * in use. An id is "package/service", and only this build's package counts.
         */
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

/**
 * Everything the first run is allowed to wait for, in one value: facts that
 * are the person's to change, and work in motion that ends by itself.
 */
data class FirstRunConditions(
    val microphoneGranted: Boolean = false,
    /** Android 13 and later ask before an app may show a notification. */
    val notificationsNeeded: Boolean = false,
    /** Granted, answered or skipped in this run: notifications are never asked twice. */
    val notificationsSettled: Boolean = false,
    val model: ModelPhase = ModelPhase.Absent,
    /** A dictation is listening or writing; it ends by a tap or by itself. */
    val isDictationBusy: Boolean = false,
    /** A dictation landed on the try-out step, or the person skipped it. */
    val trialDone: Boolean = false,
    val keyboard: KeyboardState = KeyboardState.OFF,
    val keyboardSkipped: Boolean = false,
    /** Opened again from Settings: every step is open and nothing moves by itself. */
    val isReplay: Boolean = false,
)

/**
 * The things setup needs, asked one at a time in order of dependence: the
 * microphone, notifications where Android asks for them, and the speech
 * model, which has been downloading underneath since the welcome.
 */
enum class SetupTask(@StringRes val title: Int) {
    MICROPHONE(R.string.first_run_task_microphone),
    NOTIFICATIONS(R.string.first_run_task_notifications),
    MODEL(R.string.settings_section_model),
    ;

    fun applies(conditions: FirstRunConditions): Boolean =
        this != NOTIFICATIONS || conditions.notificationsNeeded

    fun isDone(conditions: FirstRunConditions): Boolean = when (this) {
        MICROPHONE -> conditions.microphoneGranted
        NOTIFICATIONS -> !conditions.notificationsNeeded || conditions.notificationsSettled
        MODEL -> conditions.model is ModelPhase.Ready
    }

    companion object {
        /** The tracker's words: only what this phone asks. */
        fun shown(conditions: FirstRunConditions): List<SetupTask> = entries.filter { it.applies(conditions) }

        /** The first thing still open, or null when setup is complete. */
        fun current(conditions: FirstRunConditions): SetupTask? =
            shown(conditions).firstOrNull { !it.isDone(conditions) }
    }
}

/**
 * What the one button on the setup screen does right now. The screen asks one
 * thing, so its button is that thing; it is dead only while work is in motion.
 */
enum class SetupAction(@StringRes val title: Int) {
    /** Android then shows its own question, so the button says "Continue", never "Allow". */
    ASK_MICROPHONE(R.string.action_continue),
    /** The question was answered with no: only Settings can change it now. */
    OPEN_MICROPHONE_SETTINGS(R.string.action_open_settings),
    ASK_NOTIFICATIONS(R.string.action_continue),
    DOWNLOAD(R.string.setup_download),
    RETRY_DOWNLOAD(R.string.action_try_again),
    WAIT(R.string.action_continue),
    NEXT(R.string.action_continue),
    ;

    companion object {
        fun current(conditions: FirstRunConditions, microphoneRefused: Boolean): SetupAction =
            when (SetupTask.current(conditions)) {
                SetupTask.MICROPHONE -> if (microphoneRefused) OPEN_MICROPHONE_SETTINGS else ASK_MICROPHONE
                SetupTask.NOTIFICATIONS -> ASK_NOTIFICATIONS
                SetupTask.MODEL -> when (conditions.model) {
                    ModelPhase.Absent -> DOWNLOAD
                    is ModelPhase.Failed -> RETRY_DOWNLOAD
                    is ModelPhase.Ready -> NEXT
                    ModelPhase.Checking, is ModelPhase.Downloading, ModelPhase.Verifying, ModelPhase.Removing -> WAIT
                }
                null -> NEXT
            }
    }
}

/** The keyboard screen's one button: turn it on, then continue. Never force switching the default keyboard. */
enum class KeyboardAction(@StringRes val title: Int) {
    OPEN_SETTINGS(R.string.action_open_settings),
    NEXT(R.string.action_continue),
    ;

    companion object {
        fun current(state: KeyboardState): KeyboardAction = when (state) {
            KeyboardState.OFF -> OPEN_SETTINGS
            KeyboardState.ENABLED, KeyboardState.CHOSEN -> NEXT
        }
    }
}

/**
 * Whether the first run lets the person move on, and if not, why. A dead
 * button with no reason leaves a person guessing, and ends the first run
 * without an explanation for someone using TalkBack.
 */
object FirstRunGate {
    fun canAdvance(step: FirstRunStep, conditions: FirstRunConditions): Boolean {
        if (conditions.isDictationBusy) return false
        return when (step) {
            FirstRunStep.WELCOME, FirstRunStep.TOUR, FirstRunStep.READY -> true
            FirstRunStep.SETUP -> SetupTask.current(conditions) == null
            FirstRunStep.TRY_IT -> conditions.isReplay || conditions.trialDone
            FirstRunStep.KEYBOARD ->
                conditions.isReplay || conditions.keyboard != KeyboardState.OFF || conditions.keyboardSkipped
        }
    }

    /**
     * Why the screen's one ink button is dead, or null when pressing it does
     * something. On setup and on the keyboard screen the button is the task in
     * hand, so it is dead only while the model is in motion.
     */
    @StringRes
    fun deadButtonReason(step: FirstRunStep, conditions: FirstRunConditions): Int? {
        // While a take runs this outranks everything: it is the one thing the
        // person can act on right now.
        if (conditions.isDictationBusy) return R.string.first_run_reason_busy
        return when (step) {
            FirstRunStep.SETUP -> {
                if (SetupAction.current(conditions, microphoneRefused = false) != SetupAction.WAIT) return null
                when (conditions.model) {
                    is ModelPhase.Downloading -> R.string.first_run_reason_downloading
                    ModelPhase.Verifying -> R.string.first_run_reason_checking
                    else -> R.string.notice_model_getting_ready
                }
            }
            FirstRunStep.TRY_IT -> if (canAdvance(step, conditions)) null else R.string.first_run_reason_try
            FirstRunStep.WELCOME, FirstRunStep.KEYBOARD, FirstRunStep.TOUR, FirstRunStep.READY -> null
        }
    }

    /** Where a quiet "Skip" sits beside the ink button. */
    fun showsSkip(step: FirstRunStep, conditions: FirstRunConditions): Boolean {
        if (conditions.isDictationBusy) return false
        return when (step) {
            FirstRunStep.SETUP -> SetupTask.current(conditions) == SetupTask.NOTIFICATIONS
            FirstRunStep.TRY_IT -> !conditions.isReplay && !conditions.trialDone
            FirstRunStep.KEYBOARD -> conditions.keyboard == KeyboardState.OFF
            FirstRunStep.WELCOME, FirstRunStep.TOUR, FirstRunStep.READY -> false
        }
    }

    /**
     * Whether a progress block jumps to [to]. Back is always open while idle;
     * forward only when every step on the way is. A replay opens every step.
     */
    fun canJump(from: FirstRunStep, to: FirstRunStep, conditions: FirstRunConditions): Boolean {
        if (conditions.isDictationBusy || to == from) return false
        if (conditions.isReplay || to < from) return true
        return FirstRunStep.entries.subList(from.ordinal, to.ordinal).all { canAdvance(it, conditions) }
    }

    /**
     * Setup moves on by itself the moment its last task lands, so a person
     * coming back from Settings is not left looking for a button. Only when
     * it completes under their eyes, and never on a replay.
     */
    fun leavesSetupByItself(step: FirstRunStep, wasComplete: Boolean, isComplete: Boolean, isReplay: Boolean): Boolean =
        step == FirstRunStep.SETUP && !wasComplete && isComplete && !isReplay
}

/** Android's microphone question as this phone will show it, drawn before it appears. */
enum class MicrophoneQuestion(val answers: List<Int>, @StringRes val choose: Int) {
    /** Android 11 and later. */
    THREE_ANSWERS(
        listOf(R.string.first_run_mic_while_using, R.string.first_run_mic_only_once, R.string.first_run_dont_allow),
        R.string.first_run_mic_while_using,
    ),

    /** Android 10. */
    TWO_ANSWERS(listOf(R.string.first_run_android_allow, R.string.first_run_mic_deny), R.string.first_run_android_allow),
    ;

    companion object {
        fun on(sdk: Int): MicrophoneQuestion = if (sdk >= 30) THREE_ANSWERS else TWO_ANSWERS
    }
}

/**
 * What the first run shows being said and being typed. Nothing here may
 * promise more than the text pipeline does: hesitations and spoken corrections
 * are removed for English and Russian speech only, so those two show a messy
 * sentence landing clean, and every other language shows what holds for all of
 * them. The app's language stands in for the language the person will speak.
 */
object FirstRunDemo {
    fun cleansUp(languageTag: String): Boolean = languageTag == "en" || languageTag == "ru"

    /**
     * Hebrew is heard only on the Mac. A Hebrew sentence being typed would
     * promise it here, so the example stays in English; the words around it
     * (the labels and the note) are in Hebrew.
     */
    fun exampleInEnglish(languageTag: String): Boolean = languageTag == "he" || languageTag == "iw"

    @StringRes
    fun spoken(languageTag: String): Int =
        if (cleansUp(languageTag)) R.string.demo_spoken_clean else R.string.demo_spoken_plain

    @StringRes
    fun typed(languageTag: String): Int =
        if (cleansUp(languageTag)) R.string.demo_typed_clean else R.string.demo_typed_plain

    /** What the try-out suggests saying, in quotation marks. */
    @StringRes
    fun suggestion(languageTag: String): Int =
        if (cleansUp(languageTag)) R.string.demo_suggestion_clean else R.string.demo_suggestion_plain

    /** The line under the try-out: what just happened to the words. */
    @StringRes
    fun note(languageTag: String): Int =
        if (cleansUp(languageTag)) R.string.demo_note_clean else R.string.demo_note_plain
}

/**
 * Everything else the app does on Android, one picture and one sentence each,
 * from what every person will use to what a few will.
 */
enum class TourTopic {
    CLEAN_UP,
    KEYBOARD,
    TILE,
    WIDGET,
    FILES,
    HISTORY,
    WORDS,
    LANGUAGES,
    ;

    /** The topic the tour walks to by itself, once through, or null at the end. */
    val autoNext: TourTopic? get() = entries.getOrNull(ordinal + 1)

    @StringRes
    fun title(languageTag: String): Int = when (this) {
        CLEAN_UP ->
            if (FirstRunDemo.cleansUp(languageTag)) R.string.first_run_tour_clean_title else R.string.first_run_tour_plain_title
        KEYBOARD -> R.string.settings_section_keyboard
        TILE -> R.string.first_run_tour_tile_title
        WIDGET -> R.string.first_run_tour_widget_title
        FILES -> R.string.first_run_tour_files_title
        HISTORY -> R.string.first_run_tour_history_title
        WORDS -> R.string.first_run_tour_words_title
        LANGUAGES -> R.string.first_run_tour_languages_title
    }

    /** One sentence, in the words of someone who has never seen the app. */
    @StringRes
    fun detail(languageTag: String): Int = when (this) {
        CLEAN_UP ->
            if (FirstRunDemo.cleansUp(languageTag)) R.string.first_run_tour_clean_detail else R.string.first_run_tour_plain_detail
        KEYBOARD -> R.string.first_run_tour_keyboard_detail
        TILE -> R.string.first_run_tour_tile_detail
        WIDGET -> R.string.first_run_tour_widget_detail
        FILES -> R.string.first_run_tour_files_detail
        HISTORY -> R.string.first_run_tour_history_detail
        WORDS -> R.string.first_run_tour_words_detail
        // Says nothing of Hebrew: a phone does not hear it.
        LANGUAGES -> R.string.first_run_tour_languages_detail
    }

    companion object {
        const val AUTO_ADVANCE_MS: Long = 5_000L

        /** Until the person touches it the tour walks itself, so someone who only watches still sees it all. */
        fun playsByItself(isReplay: Boolean, touched: Boolean, reduceMotion: Boolean): Boolean =
            !isReplay && !touched && !reduceMotion

        /**
         * Hello in the languages the phone hears. Nothing here is translated:
         * each word is already in its own language.
         */
        val greetings: List<String> = listOf(
            "Hello", "Привет", "Γεια σου", "Bonjour", "Hola", "Hallo", "Ciao", "Cześć",
            "Olá", "Привіт", "Hej", "Ahoj", "Здравей", "Bună", "Szia", "Tere", "Moi",
            "Sveiki", "Labas", "Bok", "Živjo", "Bongu",
        )
    }
}

enum class TrialState {
    WAITING,
    LISTENING,
    WRITING,
    WRITTEN,
    NOTHING_HEARD,
    NOT_WRITTEN,
}

/** What the try-out pad shows: the state of the take it made, and its words. */
data class Trial(val state: TrialState, val text: String = "") {
    val succeeded: Boolean get() = state == TrialState.WRITTEN

    companion object {
        /** [before] holds the takes that existed when the try-out opened; the first new one is its take. */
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
