package com.waiwai.openramble.ui.theme

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.runtime.Immutable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * WAI Paper, shared on Android, iPhone, Mac, Windows and Linux.
 *
 * Generated from design/tokens.json by scripts/generate-tokens.py. Do not edit.
 */
@Immutable
data class BauspielPalette(
    val page: Color,
    val card: Color,
    val soft: Color,
    val soft2: Color,
    val soft3: Color,
    val divider: Color,
    val edge: Color,
    val caption: Color,
    val secondary: Color,
    val grey: Color,
    val ink: Color,
    val ink2: Color,
    val ink3: Color,
    val onInk: Color,
    val live: Color,
    val danger: Color,
    val dangerTint: Color,
    val red: Color,
    val redRim: Color,
    val blue: Color,
    val green: Color,
    val yellow: Color,
    val yellowRim: Color,
    val yellowEdge: Color,
    val onYellow: Color,
    val keyFace: Color,
    val keyEdge: Color,
    val onKeyEdge: Color,
    val tone: Color,
    val aura: Color,
    val liveHi: Color,
    val glass: Color,
    val glassHi: Color,
    val glassThick: Color,
    val glassRim: Color,
    val glassRimLo: Color,
    val glassEdge: Color,
    val glassShade: Color,
    val glassPress: Color,
)

object Bauspiel {
    val grid: Dp = 4.dp

    val LightPalette = BauspielPalette(
        page = Color(0xFFFFFFFF),
        card = Color(0xFFFBFAF8),
        soft = Color(0xFFF3F0ED),
        soft2 = Color(0xFFEFECE8),
        soft3 = Color(0xFFE7E3DF),
        divider = Color(0xFFDBD7D2),
        edge = Color(0xFF8A8580),
        caption = Color(0xFF6E6A64),
        secondary = Color(0xFF55504B),
        grey = Color(0xFF55504B),
        ink = Color(0xFF1B1916),
        ink2 = Color(0xFF34312D),
        ink3 = Color(0xFF494540),
        onInk = Color(0xFFFBFAF8),
        live = Color(0xFFB82A19),
        danger = Color(0xFF91322C),
        dangerTint = Color(0xFFFDE9E7),
        red = Color(0xFFB82A19),
        redRim = Color(0xFF912014),
        blue = Color(0xFF1B1916),
        green = Color(0xFF1B1916),
        yellow = Color(0xFF1B1916),
        yellowRim = Color(0xFF55504B),
        yellowEdge = Color(0xFF1B1916),
        onYellow = Color(0xFFFBFAF8),
        keyFace = Color(0xFFFBFAF8),
        keyEdge = Color(0xFF55504B),
        onKeyEdge = Color(0xFFFFFFFF),
        tone = Color(0xFFF7F3EE),
        aura = Color(0x29E5432B),
        liveHi = Color(0xFFE5432B),
        glass = Color(0x3DFFFFFF),
        glassHi = Color(0x85FFFFFF),
        glassThick = Color(0xADFFFFFF),
        glassRim = Color(0xFFFFFFFF),
        glassRimLo = Color(0x211B1916),
        glassEdge = Color(0x211B1916),
        glassShade = Color(0x331B1916),
        glassPress = Color(0x131B1916),
    )

    val DarkPalette = BauspielPalette(
        page = Color(0xFF131110),
        card = Color(0xFF1A1816),
        soft = Color(0xFF22201D),
        soft2 = Color(0xFF292724),
        soft3 = Color(0xFF312F2B),
        divider = Color(0xFF3A3734),
        edge = Color(0xFF8D8883),
        caption = Color(0xFFAFAAA4),
        secondary = Color(0xFFC8C3BE),
        grey = Color(0xFFC8C3BE),
        ink = Color(0xFFEAE7E4),
        ink2 = Color(0xFFDBD7D2),
        ink3 = Color(0xFFCBC6C1),
        onInk = Color(0xFF131110),
        live = Color(0xFFFF8171),
        danger = Color(0xFFFDB6AD),
        dangerTint = Color(0xFF36201D),
        red = Color(0xFFFF8171),
        redRim = Color(0xFFFFA196),
        blue = Color(0xFFEAE7E4),
        green = Color(0xFFEAE7E4),
        yellow = Color(0xFFEAE7E4),
        yellowRim = Color(0xFFC8C3BE),
        yellowEdge = Color(0xFFEAE7E4),
        onYellow = Color(0xFF131110),
        keyFace = Color(0xFF312F2B),
        keyEdge = Color(0xFFAFAAA4),
        onKeyEdge = Color(0xFF131110),
        tone = Color(0xFF191614),
        aura = Color(0x33FF8171),
        liveHi = Color(0xFFFF8171),
        glass = Color(0x752C2926),
        glassHi = Color(0x70544F4A),
        glassThick = Color(0xBD2C2926),
        glassRim = Color(0x8FFFFFFF),
        glassRimLo = Color(0x12FFFFFF),
        glassEdge = Color(0x6B000000),
        glassShade = Color(0x94000000),
        glassPress = Color(0x1FFFFFFF),
    )

    val LightContrastPalette = BauspielPalette(
        page = Color(0xFFFFFFFF),
        card = Color(0xFFFBFAF8),
        soft = Color(0xFFF3F0ED),
        soft2 = Color(0xFFEFECE8),
        soft3 = Color(0xFFE7E3DF),
        divider = Color(0xFFDBD7D2),
        edge = Color(0xFF55504B),
        caption = Color(0xFF55504B),
        secondary = Color(0xFF1B1916),
        grey = Color(0xFF1B1916),
        ink = Color(0xFF1B1916),
        ink2 = Color(0xFF34312D),
        ink3 = Color(0xFF494540),
        onInk = Color(0xFFFBFAF8),
        live = Color(0xFF912014),
        danger = Color(0xFF741C15),
        dangerTint = Color(0xFFFDE9E7),
        red = Color(0xFF912014),
        redRim = Color(0xFF741C15),
        blue = Color(0xFF1B1916),
        green = Color(0xFF1B1916),
        yellow = Color(0xFF1B1916),
        yellowRim = Color(0xFF55504B),
        yellowEdge = Color(0xFF1B1916),
        onYellow = Color(0xFFFBFAF8),
        keyFace = Color(0xFFFBFAF8),
        keyEdge = Color(0xFF55504B),
        onKeyEdge = Color(0xFFFFFFFF),
        tone = Color(0xFFF7F3EE),
        aura = Color(0x29E5432B),
        liveHi = Color(0xFFE5432B),
        glass = Color(0x3DFFFFFF),
        glassHi = Color(0x85FFFFFF),
        glassThick = Color(0xADFFFFFF),
        glassRim = Color(0xFFFFFFFF),
        glassRimLo = Color(0x211B1916),
        glassEdge = Color(0x211B1916),
        glassShade = Color(0x331B1916),
        glassPress = Color(0x131B1916),
    )

    val DarkContrastPalette = BauspielPalette(
        page = Color(0xFF131110),
        card = Color(0xFF1A1816),
        soft = Color(0xFF22201D),
        soft2 = Color(0xFF292724),
        soft3 = Color(0xFF312F2B),
        divider = Color(0xFF3A3734),
        edge = Color(0xFFC8C3BE),
        caption = Color(0xFFC8C3BE),
        secondary = Color(0xFFEAE7E4),
        grey = Color(0xFFEAE7E4),
        ink = Color(0xFFEAE7E4),
        ink2 = Color(0xFFDBD7D2),
        ink3 = Color(0xFFCBC6C1),
        onInk = Color(0xFF131110),
        live = Color(0xFFFFA196),
        danger = Color(0xFFFFCEC6),
        dangerTint = Color(0xFF36201D),
        red = Color(0xFFFFA196),
        redRim = Color(0xFFFFCEC6),
        blue = Color(0xFFEAE7E4),
        green = Color(0xFFEAE7E4),
        yellow = Color(0xFFEAE7E4),
        yellowRim = Color(0xFFC8C3BE),
        yellowEdge = Color(0xFFEAE7E4),
        onYellow = Color(0xFF131110),
        keyFace = Color(0xFF312F2B),
        keyEdge = Color(0xFFAFAAA4),
        onKeyEdge = Color(0xFF131110),
        tone = Color(0xFF191614),
        aura = Color(0x33FF8171),
        liveHi = Color(0xFFFF8171),
        glass = Color(0x752C2926),
        glassHi = Color(0x70544F4A),
        glassThick = Color(0xBD2C2926),
        glassRim = Color(0x8FFFFFFF),
        glassRimLo = Color(0x12FFFFFF),
        glassEdge = Color(0x6B000000),
        glassShade = Color(0x94000000),
        glassPress = Color(0x1FFFFFFF),
    )

    object Brand {
        val tileStart: Color = Color(0xFFFFDB3C)
        val tileEnd: Color = Color(0xFFFFBF16)
        val letter: Color = Color(0xFF131322)
        val dotLight: Color = Color(0xFFF62F10)
        val dotDark: Color = Color(0xFFFF5036)
    }

    object Radius {
        val small: Dp = 2.dp
        val block: Dp = 12.dp
        val large: Dp = 24.dp
        val pane: Dp = 16.dp
    }

    object Line {
        val focusRing: Dp = 2.dp
        val focusGap: Dp = 3.dp
        val field: Dp = 1.5.dp
        val fieldFocus: Dp = 3.dp
        val selectionBar: Dp = 3.dp
        val contrastEdge: Dp = 1.dp
        val segmentEdge: Dp = 1.dp
        val quietUnderline: Dp = 2.dp
        val capsuleEdge: Dp = 1.5.dp
    }

    object Size {
        val control: Dp = 44.dp
        val controlWide: Dp = 52.dp
        val target: Dp = 44.dp
        val buttonMinWidth: Dp = 72.dp
        val buttonPadding: Dp = 16.dp
        val buttonGap: Dp = 8.dp
        val quietPadding: Dp = 8.dp
        val record: Dp = 84.dp
        val recordFace: Dp = 64.dp
        val recordRim: Dp = 6.dp
        val recordLift: Dp = 2.dp
        val stop: Dp = 72.dp
        val stopRim: Dp = 5.dp
        val stopRadius: Dp = 6.dp
        val iconBlock: Dp = 36.dp
        val icon: Dp = 20.dp
        val keyCap: Dp = 28.dp
        val keyCapRim: Dp = 2.dp
        val keyCapPadding: Dp = 8.dp
        val switchWidth: Dp = 52.dp
        val switchHeight: Dp = 32.dp
        val switchInset: Dp = 3.dp
        val segment: Dp = 40.dp
        val segmentPadding: Dp = 16.dp
        val trayInset: Dp = 2.dp
        val fieldPadding: Dp = 12.dp
        val rowPaddingVertical: Dp = 12.dp
        val rowPaddingHorizontal: Dp = 16.dp
        val progressBlock: Dp = 16.dp
        val progressGap: Dp = 4.dp
        val capsuleHeight: Dp = 36.dp
        val capsuleRadius: Dp = 18.dp
        val capsuleMinWidth: Dp = 192.dp
    }

    object Typography {
        enum class Face { Label, Text, System }

        @Immutable
        data class Role(
            val face: Face,
            val size: TextUnit,
            val lineHeight: TextUnit,
            val trackingRatio: Float,
            val tabular: Boolean,
        )

        val display = Role(Face.Text, 40.sp, 42.sp, -0.02f, false)
        val title = Role(Face.Text, 28.sp, 32.sp, -0.02f, false)
        val heading = Role(Face.Label, 20.sp, 24.sp, 0f, false)
        val label = Role(Face.Label, 17.sp, 22.sp, 0f, false)
        val labelCompact = Role(Face.Label, 15.sp, 20.sp, 0f, false)
        val smallLabel = Role(Face.Label, 13.sp, 18.sp, 0.02f, false)
        val timer = Role(Face.Label, 17.sp, 22.sp, 0f, true)
        val wordsLarge = Role(Face.Text, 28.sp, 36.sp, 0f, false)
        val words = Role(Face.Text, 20.sp, 28.sp, 0f, false)
        val wordsSmall = Role(Face.Text, 17.sp, 26.sp, 0f, false)
        val body = Role(Face.System, 17.sp, 22.sp, 0f, false)
        val note = Role(Face.System, 15.sp, 20.sp, 0f, false)
        val meta = Role(Face.System, 13.sp, 18.sp, 0f, true)
    }

    object Motion {
        object Curves {
            val pressIn: Easing = CubicBezierEasing(0.2f, 0f, 0f, 1f)
            val spring: Easing = CubicBezierEasing(0.22f, 1f, 0.36f, 1f)
            val out: Easing = CubicBezierEasing(0.2f, 0.8f, 0.2f, 1f)
            val ease: Easing = CubicBezierEasing(0.25f, 0.1f, 0.25f, 1f)
        }

        object Ms {
            const val press: Int = 90
            const val release: Int = 150
            const val quick: Int = 180
            const val slide: Int = 150
            const val move: Int = 240
            const val capsuleIn: Int = 150
            const val capsuleOut: Int = 200
            const val doneIn: Int = 150
            const val settle: Int = 500
            const val skylinePack: Int = 300
            const val skylineHold: Int = 180
            const val skylineStep: Int = 250
            const val dotsLand: Int = 120
            const val dotsStagger: Int = 60
            const val dotsHop: Int = 300
            const val dotsLoop: Int = 900
            const val dotsPulse: Int = 1000
            const val crossFade: Int = 120
            const val doneHold: Int = 1500
            const val copiedHold: Int = 1000
            const val stalled: Int = 10000
        }

        val flatTravel: Dp = 1.dp
        val capsuleTravel: Dp = 4.dp
        val dotsDrop: Dp = 4.dp
        val dotsHopHeight: Dp = 3.dp
        const val doneScale: Float = 0.8f
        const val stopScale: Float = 0.857f
        const val pulseLow: Float = 0.4f
    }
}
