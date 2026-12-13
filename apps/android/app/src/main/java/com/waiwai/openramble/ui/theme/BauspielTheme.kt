package com.waiwai.openramble.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.em
import com.waiwai.openramble.R

val GeologicaBauspielFamily = FontFamily(
    Font(R.font.geologica_bauspiel_light, FontWeight.Light),
    Font(R.font.geologica_bauspiel_light, FontWeight.Normal),
    Font(R.font.geologica_bauspiel_medium, FontWeight.Medium),
    Font(R.font.geologica_bauspiel_bold, FontWeight.Bold),
    Font(R.font.geologica_bauspiel_extrabold, FontWeight.ExtraBold),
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
)

/**
 * The style for the person's own words (a take, a dictionary entry, text
 * being typed) and for text that is the same in every language. Each
 * paragraph runs the way it is written, whatever language the app is in.
 */
fun Bauspiel.Typography.Role.contentStyle(): TextStyle = style(TextDirection.Content)

private fun Bauspiel.Typography.Role.style(direction: TextDirection): TextStyle {
    return TextStyle(
        fontFamily = if (face == Bauspiel.Typography.Face.System) FontFamily.Default else GeologicaBauspielFamily,
        fontWeight = when (face) {
            Bauspiel.Typography.Face.System -> FontWeight.Normal
            Bauspiel.Typography.Face.Text -> FontWeight.Light
            Bauspiel.Typography.Face.Label -> FontWeight.Medium
        },
        fontSize = size,
        lineHeight = lineHeight,
        letterSpacing = trackingRatio.em,
        fontFeatureSettings = if (tabular) "tnum" else null,
        textDirection = direction,
    )
}

@Composable
fun BauspielTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val palette = if (darkTheme) Bauspiel.DarkPalette else Bauspiel.LightPalette
    val colorScheme = if (darkTheme) {
        darkColorScheme(
            primary = palette.ink,
            onPrimary = palette.onInk,
            background = palette.page,
            onBackground = palette.ink,
            surface = palette.page,
            onSurface = palette.ink,
            surfaceVariant = palette.soft,
            onSurfaceVariant = palette.secondary,
            outline = palette.edge,
            error = palette.danger,
        )
    } else {
        lightColorScheme(
            primary = palette.ink,
            onPrimary = palette.onInk,
            background = palette.page,
            onBackground = palette.ink,
            surface = palette.page,
            onSurface = palette.ink,
            surfaceVariant = palette.soft,
            onSurfaceVariant = palette.secondary,
            outline = palette.edge,
            error = palette.danger,
        )
    }

    CompositionLocalProvider(LocalBauspielPalette provides palette) {
        MaterialTheme(
            colorScheme = colorScheme,
            content = content,
        )
    }
}
