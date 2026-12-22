package com.waiwai.openramble

import com.waiwai.openramble.model.LicenceText
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.io.File

class LicenceTextTest {
    @Test
    fun `a wrapped paragraph becomes one line`() {
        assertEquals(
            "Permission is hereby granted, free of charge, to any person obtaining a copy of this software.\n\nSecond.",
            LicenceText.unwrapped("Permission is hereby granted, free of charge, to any person obtaining\na copy of this software.\n\n\nSecond.\n"),
        )
    }

    @Test
    fun `headings lose their marks and lines their rules`() {
        assertEquals("Third-party\n\nModels\n\nText", LicenceText.unwrapped("# Third-party\n\n## Models\nText\n-----------\n"))
    }

    @Test
    fun `list entries stay apart and take their own wrapped lines`() {
        assertEquals(
            "- Golos (share-alike): Nikolay Karpov, Alexander Denisenko and Fedor Minkin, Salute Developers\n- Dusha",
            LicenceText.unwrapped("- Golos (share-alike): Nikolay Karpov, Alexander Denisenko and Fedor Minkin,\n  Salute Developers\n- Dusha\n"),
        )
    }

    @Test
    fun `short lines were ended by their writer`() {
        assertEquals("Copyright (c) 2024 One\nCopyright (c) 2025 Two", LicenceText.unwrapped("Copyright (c) 2024 One\nCopyright (c) 2025 Two"))
    }

    @Test
    fun `a link says its address`() {
        assertEquals(
            "Under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/), revision d3ba",
            LicenceText.unwrapped("Under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), revision `d3ba`"),
        )
    }

    @Test
    fun `no word of the shipped licences is lost`() {
        val words = Regex("""[\p{L}\p{N}]+""")
        for (name in listOf("LICENSE.txt", "THIRD_PARTY_LICENSES.md", "Onest-OFL.txt")) {
            val text = File("src/main/assets/$name").readText()
            val shown = LicenceText.unwrapped(text)
            assertEquals(name, words.findAll(text).map { it.value }.toList(), words.findAll(shown).map { it.value }.toList())
            assertFalse(name, shown.lines().any { it.startsWith("#") || it.startsWith("---") })
        }
    }
}
