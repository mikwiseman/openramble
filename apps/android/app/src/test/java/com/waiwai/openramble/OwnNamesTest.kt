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

        names.search(takes)
        names.search(takes.map { it.copy(unseen = true) })
        assertEquals(listOf("iPhone"), names.known)
        assertEquals(listOf(listOf("Мой iPhone", "Новый iPhone")), searches)

        names.search(takes.take(1))
        assertEquals("Deleted dictations are forgotten names", emptyList<String>(), names.known)
        assertEquals(1, searches.size)
    }
}
