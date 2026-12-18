package com.waiwai.openramble

import android.os.Build
import com.waiwai.openramble.ui.components.GlassAccessibilitySettings
import com.waiwai.openramble.ui.components.GlassTier
import com.waiwai.openramble.ui.components.resolveGlassTier
import org.junit.Assert.assertEquals
import org.junit.Test

class GlassSurfaceTest {
    @Test
    fun android13AndNewerUsesFullRefractionTier() {
        assertEquals(
            GlassTier.FULL_REFRACTION,
            resolveGlassTier(Build.VERSION_CODES.TIRAMISU, GlassAccessibilitySettings()),
        )
        assertEquals(
            GlassTier.FULL_REFRACTION,
            resolveGlassTier(36, GlassAccessibilitySettings()),
        )
    }

    @Test
    fun android12UsesBlurFallbackTier() {
        assertEquals(
            GlassTier.BLUR_FALLBACK,
            resolveGlassTier(Build.VERSION_CODES.S, GlassAccessibilitySettings()),
        )
        assertEquals(
            GlassTier.BLUR_FALLBACK,
            resolveGlassTier(Build.VERSION_CODES.S_V2, GlassAccessibilitySettings()),
        )
    }

    @Test
    fun android10And11UseTonalScrimTier() {
        assertEquals(
            GlassTier.TONAL_SCRIM,
            resolveGlassTier(Build.VERSION_CODES.Q, GlassAccessibilitySettings()),
        )
        assertEquals(
            GlassTier.TONAL_SCRIM,
            resolveGlassTier(Build.VERSION_CODES.R, GlassAccessibilitySettings()),
        )
    }

    @Test
    fun reducedTransparencyOrHighContrastDropsToTonalScrim() {
        assertEquals(
            GlassTier.TONAL_SCRIM,
            resolveGlassTier(
                Build.VERSION_CODES.TIRAMISU,
                GlassAccessibilitySettings(reduceTransparency = true),
            ),
        )
        assertEquals(
            GlassTier.TONAL_SCRIM,
            resolveGlassTier(
                36,
                GlassAccessibilitySettings(increaseContrast = true),
            ),
        )
    }
}
