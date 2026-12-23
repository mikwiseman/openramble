package com.waiwai.openramble

import com.waiwai.openramble.model.OwnNames
import com.waiwai.openramble.model.Take
import com.waiwai.openramble.model.TakeState
import org.junit.Assert.assertEquals
import org.junit.Test

class OwnNamesTest {
    private fun take(text: String, state: TakeState = TakeState.WRITTEN, stranger: Boolean = false) =
        Take(text = text, state = state, voiceLockSuppressed = stranger)

    @Test
    fun `the kept words are searched, and only again when they change`() {
        val searches = mutableListOf<List<String>>()
        val names = OwnNames { texts ->
            searches += texts
            listOf("iPhone")
        }
        val takes = listOf(
            take("Мой iPhone"),
            take("Чужой iPhone", stranger = true),
            take("", TakeState.WRITING),
            take("Новый iPhone"),
        )

        assertEquals(listOf("iPhone"), names.of(takes))
        assertEquals(listOf("iPhone"), names.of(takes))
        assertEquals(listOf(listOf("Мой iPhone", "Новый iPhone")), searches)

        assertEquals("Deleted dictations are forgotten names", emptyList<String>(), names.of(takes.take(1)))
        assertEquals(1, searches.size)
    }
}
