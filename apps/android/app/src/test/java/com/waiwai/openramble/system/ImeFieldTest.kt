package com.waiwai.openramble.system

import android.text.InputType
import com.waiwai.openramble.system.OpenRambleImeService.Field
import org.junit.Assert.assertEquals
import org.junit.Test

class ImeFieldTest {
    private fun text(variation: Int) = Field.from(InputType.TYPE_CLASS_TEXT or variation or InputType.TYPE_TEXT_FLAG_CAP_WORDS)

    @Test
    fun namesAndPostalAddressesKeepWordSpaces() {
        assertEquals(Field.PROSE, text(InputType.TYPE_TEXT_VARIATION_PERSON_NAME))
        assertEquals(Field.PROSE, text(InputType.TYPE_TEXT_VARIATION_POSTAL_ADDRESS))
        assertEquals(Field.PROSE, text(InputType.TYPE_TEXT_VARIATION_NORMAL))
        assertEquals(Field.PROSE, text(InputType.TYPE_TEXT_VARIATION_EMAIL_SUBJECT))
    }

    @Test
    fun linksAndMailStayExactAndPasswordsStaySecret() {
        assertEquals(Field.EXACT, text(InputType.TYPE_TEXT_VARIATION_URI))
        assertEquals(Field.EXACT, text(InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS))
        assertEquals(Field.EXACT, text(InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS))
        assertEquals(Field.SECRET, text(InputType.TYPE_TEXT_VARIATION_PASSWORD))
        assertEquals(Field.SECRET, text(InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD))
        assertEquals(Field.SECRET, text(InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD))
        assertEquals(Field.SECRET, Field.from(InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD))
        assertEquals(Field.EXACT, Field.from(InputType.TYPE_CLASS_NUMBER))
        assertEquals(Field.SECRET, Field.from(null))
    }
}
