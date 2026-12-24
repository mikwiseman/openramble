package com.waiwai.openramble.model

/**
 * What becomes of a recording while somebody else has the microphone: a call, an assistant or another app. Android
 * hands out silence meanwhile and gives the microphone back by itself.
 */
internal enum class MicrophoneBreak {
    /** The microphone is here. */
    NONE,

    /** The recording is paused, and goes on by itself. */
    WAITS,

    /** What was heard until then is written. */
    OVER;

    companion object {
        /**
         * A phone rings for 30 seconds at most before the mailbox answers (3GPP TS 22.082), and “I'll call you back”
         * is over sooner than that. After a longer call nobody expects a microphone that opens by itself.
         * MicrophoneBreak.swift has the same.
         */
        const val LIMIT_MS = 45_000L

        /** A recording that has heard less than this is none. */
        const val SHORTEST_SEC = 0.25

        /** [awayMs] is how long the microphone is away, and [heardSec] what the recording has heard until now. */
        fun of(awayMs: Long, heardSec: Double): MicrophoneBreak = when {
            awayMs <= 0L -> NONE
            // Begun in the middle of a call, there is nothing to go on with.
            heardSec < SHORTEST_SEC || awayMs >= LIMIT_MS -> OVER
            else -> WAITS
        }
    }
}
