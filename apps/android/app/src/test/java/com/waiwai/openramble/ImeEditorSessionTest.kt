package com.waiwai.openramble

import com.waiwai.openramble.system.ImeEditorSession
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class ImeEditorSessionTest {
    private val session = ImeEditorSession<Any>()
    private val first = Any()
    private val second = Any()

    @Test
    fun returningToTheOriginalEditorDoesNotRevivePendingDictation() {
        session.start(first, false)
        val pending = checkNotNull(session.current(first))
        session.start(second, false)
        assertNotSame(pending, session.current(second))
        session.start(first, false)
        assertNotSame(pending, session.current(first))
    }

    @Test
    fun onlyAnUninterruptedRestartKeepsTheRecordingTarget() {
        session.start(first, false)
        val pending = checkNotNull(session.current(first))
        session.start(first, true)
        assertSame(pending, session.current(first))
        session.start(first, false)
        assertNotSame(pending, session.current(first))
        val next = checkNotNull(session.current(first))
        session.start(second, true)
        assertNotSame(next, session.current(second))
    }

    @Test
    fun aChangeBeforeTheLifecycleCallbackInvalidatesTheTarget() {
        session.start(first, false)
        assertNull(session.current(second))
        assertNull(session.current(first))
        session.start(first, false)
        assertNull(session.current(null))
        assertNull(session.current(first))
    }

    @Test
    fun closingTheKeyboardEndsTheSession() {
        session.start(first, false)
        val pending = checkNotNull(session.current(first))
        session.finish()
        assertNull(session.current(first))
        session.start(first, true)
        assertNotSame(pending, session.current(first))
    }
}
