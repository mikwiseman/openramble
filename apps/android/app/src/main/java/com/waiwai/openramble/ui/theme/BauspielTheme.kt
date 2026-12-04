package com.waiwai.openramble.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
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

fun Bauspiel.Typography.Role.textStyle(): TextStyle {
    val weight = when (face) {
        Bauspiel.Typography.Face.Label -> FontWeight.Bold
        Bauspiel.Typography.Face.Text -> FontWeight.Light
    }
    return TextStyle(
        fontFamily = GeologicaBauspielFamily,
        fontWeight = weight,
        fontSize = size,
        lineHeight = lineHeight,
        letterSpacing = trackingRatio.em,
        fontFeatureSettings = if (tabular) "tnum" else null,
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
            onSurfaceVariant = palette.grey,
            outline = palette.edge,
            error = palette.red,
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
            onSurfaceVariant = palette.grey,
            outline = palette.edge,
            error = palette.red,
        )
    }

    CompositionLocalProvider(LocalBauspielPalette provides palette) {
        MaterialTheme(
            colorScheme = colorScheme,
            content = content,
        )
    }
}
