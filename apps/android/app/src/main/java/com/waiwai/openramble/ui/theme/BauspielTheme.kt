package com.waiwai.openramble.ui.theme

import android.app.UiModeManager
import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.Hyphens
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.em
import com.waiwai.openramble.R
import com.waiwai.openramble.ui.components.LocalGlassAccessibility
import com.waiwai.openramble.ui.components.rememberGlassAccessibility

/**
 * Onest draws Latin and Cyrillic but has no Greek and no Hebrew letters.
 * Android fills a letter a font lacks one glyph at a time from the system's
 * own fallback chain, at the nearest weight that font has: on stock Android,
 * Greek from Roboto and Hebrew from Noto Sans Hebrew, the faces the rest of
 * the phone reads those languages in. That is the choice, made on purpose and
 * left to the system: a
 * `Typeface.CustomFallbackBuilder` would only name the same fonts and lose
 * whatever a phone maker installs in their place. The Mac and iPhone choose
 * the system font at Onest's weight in `design/OnestCascade.swift`, and
 * Windows and Linux name theirs in `design/tokens.json`.
 */
val OnestFamily = FontFamily(
    Font(R.font.onest_regular, FontWeight.Light),
    Font(R.font.onest_regular, FontWeight.Normal),
    Font(R.font.onest_medium, FontWeight.Medium),
    Font(R.font.onest_bold, FontWeight.Bold),
    Font(R.font.onest_bold, FontWeight.ExtraBold),
)

val LocalBauspielPalette = staticCompositionLocalOf { Bauspiel.LightPalette }

val BauspielPaletteCurrent: BauspielPalette
    @Composable
    @ReadOnlyComposable
    get() = LocalBauspielPalette.current

/**
 * The style for the app's own words. They run the way the app's language
 * runs, never the way their first letter suggests: a Hebrew sentence that
 * opens with "OpenRamble" is still a right-to-left sentence.
 */
@Composable
@ReadOnlyComposable
fun Bauspiel.Typography.Role.textStyle(): TextStyle = style(
    if (LocalLayoutDirection.current == LayoutDirection.Rtl) TextDirection.Rtl else TextDirection.Ltr,
    // Only a word that is wider than its whole line gets one, such as the German one for privacy in large text.
).copy(hyphens = Hyphens.Auto)

/**
 * The same for a sentence or two that stand alone. The lines come out about equally long,
 * so no single word is left on the last one. Very large letters need every place to break.
 */
@Composable
@ReadOnlyComposable
fun Bauspiel.Typography.Role.balancedStyle(): TextStyle = textStyle().let {
    if (LocalDensity.current.fontScale > 1.3f) it else it.copy(lineBreak = LineBreak.Heading, hyphens = Hyphens.None)
}

/**
 * The style for the person's own words (a take, a dictionary entry, text
 * being typed) and for text that is the same in every language. Each
 * paragraph runs the way it is written, whatever language the app is in.
 */
fun Bauspiel.Typography.Role.contentStyle(): TextStyle = style(TextDirection.Content)

private fun Bauspiel.Typography.Role.style(direction: TextDirection): TextStyle {
    return TextStyle(
        fontFamily = if (face == Bauspiel.Typography.Face.System) FontFamily.Default else OnestFamily,
        fontWeight = when (face) {
            Bauspiel.Typography.Face.System -> FontWeight.Normal
            Bauspiel.Typography.Face.Text -> FontWeight.Normal
            Bauspiel.Typography.Face.Label -> FontWeight.Medium
        },
        fontSize = size,
        lineHeight = lineHeight,
        letterSpacing = trackingRatio.em,
        fontFeatureSettings = if (tabular) "tnum" else null,
        textDirection = direction,
    )
}

private val BauspielShapes = Shapes(
    extraSmall = RoundedCornerShape(Bauspiel.Radius.small),
    small = RoundedCornerShape(Bauspiel.Radius.block),
    medium = RoundedCornerShape(Bauspiel.Radius.pane),
    large = RoundedCornerShape(Bauspiel.Radius.large),
    extraLarge = RoundedCornerShape(Bauspiel.Radius.large),
)

@Composable
private fun rememberHighContrast(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val uiMode = context.getSystemService(UiModeManager::class.java)
            (uiMode?.contrast ?: 0f) >= 0.5f
        } else {
            false
        }
    }
}

@Composable
fun BauspielTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    highContrast: Boolean = rememberHighContrast(),
    content: @Composable () -> Unit,
) {
    val palette = when {
        darkTheme && highContrast -> Bauspiel.DarkContrastPalette
        darkTheme -> Bauspiel.DarkPalette
        highContrast -> Bauspiel.LightContrastPalette
        else -> Bauspiel.LightPalette
    }

    // Material puts dialogs and menus on these: `well` alone is see-through.
    val wellSurface = palette.well.compositeOver(palette.sheet)
    val wellHiSurface = palette.wellHi.compositeOver(palette.sheet)

    val colorScheme = if (darkTheme) {
        darkColorScheme(
            primary = palette.ink,
            onPrimary = palette.onInk,
            primaryContainer = wellHiSurface,
            onPrimaryContainer = palette.ink,
            secondary = palette.secondary,
            onSecondary = palette.sheet,
            secondaryContainer = wellSurface,
            onSecondaryContainer = palette.ink,
            tertiary = palette.live,
            onTertiary = palette.sheet,
            background = palette.ground,
            onBackground = palette.ink,
            surface = palette.sheet,
            onSurface = palette.ink,
            surfaceVariant = wellSurface,
            onSurfaceVariant = palette.secondary,
            surfaceContainerLowest = palette.ground,
            surfaceContainerLow = palette.sheet,
            surfaceContainer = palette.raised,
            surfaceContainerHigh = wellSurface,
            surfaceContainerHighest = wellHiSurface,
            outline = palette.edge,
            outlineVariant = palette.hairline,
            error = palette.danger,
            onError = palette.sheet,
            errorContainer = palette.dangerTint,
            onErrorContainer = palette.danger,
        )
    } else {
        lightColorScheme(
            primary = palette.ink,
            onPrimary = palette.onInk,
            primaryContainer = wellHiSurface,
            onPrimaryContainer = palette.ink,
            secondary = palette.secondary,
            onSecondary = palette.sheet,
            secondaryContainer = wellSurface,
            onSecondaryContainer = palette.ink,
            tertiary = palette.live,
            onTertiary = palette.sheet,
            background = palette.ground,
            onBackground = palette.ink,
            surface = palette.sheet,
            onSurface = palette.ink,
            surfaceVariant = wellSurface,
            onSurfaceVariant = palette.secondary,
            surfaceContainerLowest = palette.ground,
            surfaceContainerLow = palette.sheet,
            surfaceContainer = palette.raised,
            surfaceContainerHigh = wellSurface,
            surfaceContainerHighest = wellHiSurface,
            outline = palette.edge,
            outlineVariant = palette.hairline,
            error = palette.danger,
            onError = palette.sheet,
            errorContainer = palette.dangerTint,
            onErrorContainer = palette.danger,
        )
    }

    val typography = Typography(
        displayLarge = Bauspiel.Typography.display.textStyle(),
        headlineLarge = Bauspiel.Typography.title.textStyle(),
        headlineSmall = Bauspiel.Typography.heading.textStyle(),
        titleMedium = Bauspiel.Typography.label.textStyle(),
        titleSmall = Bauspiel.Typography.labelCompact.textStyle(),
        bodyLarge = Bauspiel.Typography.body.textStyle(),
        bodyMedium = Bauspiel.Typography.note.textStyle(),
        bodySmall = Bauspiel.Typography.meta.textStyle(),
        labelLarge = Bauspiel.Typography.label.textStyle(),
        labelMedium = Bauspiel.Typography.labelCompact.textStyle(),
        labelSmall = Bauspiel.Typography.smallLabel.textStyle(),
    )

    CompositionLocalProvider(LocalBauspielPalette provides palette, LocalGlassAccessibility provides rememberGlassAccessibility()) {
        MaterialTheme(
            colorScheme = colorScheme,
            shapes = BauspielShapes,
            typography = typography,
            content = content,
        )
    }
}
