package com.waiwai.openramble

import com.waiwai.openramble.model.ShapedLine
import com.waiwai.openramble.model.ShapedLine.Kind
import org.junit.Assert.assertEquals
import org.junit.Test

/** The same cases as `apps/desktop/tests/shape.test.mjs`. */
class ShapedLineTest {

    @Test
    fun marksBecomeKindsAndLeaveTheWords() = assertEquals(
        listOf(
            ShapedLine(Kind.TITLE, "Launch"),
            ShapedLine(Kind.POINT, "The build is ready"),
            ShapedLine(Kind.TASK, "Send the notes"),
        ),
        ShapedLine.of("# Launch\n\n- The build is ready\n\n- [ ] Send the notes"),
    )

    @Test
    fun aDashInsideALineIsOnlyASign() = assertEquals(
        listOf(ShapedLine(Kind.TEXT, "Hi,"), ShapedLine(Kind.TEXT, "Ticket # 4 - it is open")),
        ShapedLine.of("Hi,\n\nTicket # 4 - it is open"),
    )
}
