package com.waiwai.openramble

import com.waiwai.openramble.model.MicrophoneBreak
import com.waiwai.openramble.model.MicrophoneBreak.NONE
import com.waiwai.openramble.model.MicrophoneBreak.OVER
import com.waiwai.openramble.model.MicrophoneBreak.WAITS
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same rule as on the iPhone, in MicrophoneBreakTests.swift. */
class MicrophoneBreakTest {
    @Test
    fun aRecordingWaitsForAShortCallAndNotForALongOne() {
        assertEquals(NONE, MicrophoneBreak.of(awayMs = 0, heardSec = 0.0))
        assertEquals(NONE, MicrophoneBreak.of(awayMs = 0, heardSec = 600.0))
        assertEquals(WAITS, MicrophoneBreak.of(awayMs = 1, heardSec = 2.0))
        assertEquals("a phone that rings until the mailbox answers", WAITS, MicrophoneBreak.of(awayMs = 30_000, heardSec = 2.0))
        assertEquals(WAITS, MicrophoneBreak.of(MicrophoneBreak.LIMIT_MS - 1, heardSec = 2.0))
        assertEquals(OVER, MicrophoneBreak.of(MicrophoneBreak.LIMIT_MS, heardSec = 2.0))
        assertTrue(MicrophoneBreak.LIMIT_MS in 30_000..60_000)
    }

    @Test
    fun aRecordingThatHasHeardNothingHasNothingToWaitFor() {
        assertEquals(OVER, MicrophoneBreak.of(awayMs = 1, heardSec = 0.0))
        assertEquals(OVER, MicrophoneBreak.of(awayMs = 1, heardSec = 0.24))
        assertEquals(WAITS, MicrophoneBreak.of(awayMs = 1, heardSec = 0.25))
    }
}
