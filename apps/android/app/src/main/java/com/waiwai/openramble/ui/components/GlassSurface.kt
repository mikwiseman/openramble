package com.waiwai.openramble.ui.components

import android.animation.ValueAnimator
import android.app.UiModeManager
import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.view.WindowManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent

/**
 * Three-tier floating glass control layer (HANDOFF.md §4.3):
 * - Android 13+ (API 33+): full glass with specular rim, translucent gradient, and elevation.
 * - Android 12–12L (API 31–32): blur/tint fallback without refraction.
 * - Android 10–11 (API 29–30), reduced transparency, high contrast, or Battery Saver:
 *   complete tonal scrim with a hairline edge and identical shapes.
 */
enum class GlassTier {
    FULL_REFRACTION,
    BLUR_FALLBACK,
    TONAL_SCRIM,
}

@Immutable
data class GlassAccessibilitySettings(
    val reduceTransparency: Boolean = false,
    val increaseContrast: Boolean = false,
    val showBorders: Boolean = false,
    val reduceMotion: Boolean = false,
)

fun resolveGlassTier(
    sdkInt: Int = Build.VERSION.SDK_INT,
    accessibility: GlassAccessibilitySettings = GlassAccessibilitySettings(),
): GlassTier {
    if (accessibility.reduceTransparency || accessibility.increaseContrast || sdkInt < Build.VERSION_CODES.S) {
        return GlassTier.TONAL_SCRIM
    }
    if (sdkInt < Build.VERSION_CODES.TIRAMISU) {
        return GlassTier.BLUR_FALLBACK
    }
    return GlassTier.FULL_REFRACTION
}

fun readGlassAccessibility(context: Context): GlassAccessibilitySettings {
    val power = context.getSystemService(PowerManager::class.java)
    val batterySaver = power?.isPowerSaveMode == true

    val crossWindowBlurDisabled = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        val wm = context.getSystemService(WindowManager::class.java)
        wm != null && !wm.isCrossWindowBlurEnabled
    } else {
        true
    }

    val highContrast = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
        val uiMode = context.getSystemService(UiModeManager::class.java)
        (uiMode?.contrast ?: 0f) >= 0.5f
    } else {
        false
    }

    val reduceMotion = !ValueAnimator.areAnimatorsEnabled()
    val reduceTransparency = batterySaver || crossWindowBlurDisabled

    return GlassAccessibilitySettings(
        reduceTransparency = reduceTransparency,
        increaseContrast = highContrast,
        showBorders = highContrast || reduceTransparency,
        reduceMotion = reduceMotion,
    )
}

/** Asked of the system once for a page, in the theme: a page has many floating things, and each asked four services. */
val LocalGlassAccessibility = compositionLocalOf { GlassAccessibilitySettings() }

/** Read again when the window comes back to the front, for instance from the switches at the top of the screen. */
@Composable
fun rememberGlassAccessibility(): GlassAccessibilitySettings {
    val context = LocalContext.current
    val focused = LocalWindowInfo.current.isWindowFocused
    return remember(context, focused) { readGlassAccessibility(context) }
}

/**
 * Floating control-layer glass surface. Never apply to content cards, lists,
 * Settings rows, dialogs, or the IME keyboard; never nest glass on glass.
 */
@Composable
fun Modifier.floatingGlass(
    shape: Shape,
    thick: Boolean = false,
    tint: Color? = null,
): Modifier {
    val palette = BauspielPaletteCurrent
    val a11y = LocalGlassAccessibility.current
    val tier = resolveGlassTier(Build.VERSION.SDK_INT, a11y)

    if (tier == GlassTier.TONAL_SCRIM) {
        val scrim = when {
            tint != null -> tint
            a11y.increaseContrast -> palette.raised
            else -> palette.raised.copy(alpha = 0.94f)
        }
        return this
            .shadow(elevation = 4.dp, shape = shape, clip = false)
            .clip(shape)
            .background(scrim, shape)
            .border(1.dp, if (tint != null) Color.Transparent else palette.edge, shape)
    }

    val fillBrush = when {
        tint != null -> Brush.verticalGradient(
            colors = listOf(
                tint.copy(alpha = 0.92f),
                tint,
            ),
        )
        thick -> Brush.verticalGradient(
            colors = listOf(palette.glassThick, palette.glassThick),
        )
        else -> Brush.verticalGradient(
            colors = listOf(palette.glassHi, palette.glass),
        )
    }

    // Diagonal specular rim: bright top-left and bottom-right, softer between.
    val rimBrush = Brush.linearGradient(
        colorStops = arrayOf(
            0.00f to palette.glassRim,
            0.30f to palette.glassRimLo,
            0.70f to palette.glassRimLo,
            1.00f to palette.glassRim.copy(alpha = 0.72f),
        ),
        start = Offset.Zero,
        end = Offset(Float.POSITIVE_INFINITY, Float.POSITIVE_INFINITY),
    )

    return this
        .shadow(
            elevation = if (tier == GlassTier.FULL_REFRACTION) 10.dp else 6.dp,
            shape = shape,
            ambientColor = palette.glassShade,
            spotColor = palette.glassShade,
            clip = false,
        )
        .clip(shape)
        .background(palette.sheet.copy(alpha = if (thick) 0.72f else 0.56f), shape)
        .background(fillBrush, shape)
        .border(1.dp, rimBrush, shape)
}
