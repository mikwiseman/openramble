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
 * Bauspiel: the visual language OpenRamble speaks on Android, iPhone, Mac, Windows and Linux.
 *
 * Generated from design/tokens.json by scripts/generate-tokens.py. Do not edit.
 */
@Immutable
data class BauspielPalette(
    val page: Color,
    val ink: Color,
    val ink2: Color,
    val ink3: Color,
    val grey: Color,
    val soft: Color,
    val soft2: Color,
    val soft3: Color,
    val edge: Color,
    val onInk: Color,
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
)

object Bauspiel {
    val grid: Dp = 4.dp

    val LightPalette = BauspielPalette(
        page = Color(0xFFFBFAF6),
        ink = Color(0xFF161616),
        ink2 = Color(0xFF33322F),
        ink3 = Color(0xFF45433E),
        grey = Color(0xFF615F59),
        soft = Color(0xFFE9E5DA),
        soft2 = Color(0xFFDDD8CB),
        soft3 = Color(0xFFD0CABC),
        edge = Color(0xFF85817A),
        onInk = Color(0xFFFBFAF6),
        red = Color(0xFFE03A26),
        redRim = Color(0xFFA82616),
        blue = Color(0xFF2456C8),
        green = Color(0xFF2F8F5B),
        yellow = Color(0xFFF4C21C),
        yellowRim = Color(0xFFC99A0A),
        yellowEdge = Color(0xFF161616),
        onYellow = Color(0xFF161616),
        keyFace = Color(0xFFFBFAF6),
        keyEdge = Color(0xFF161616),
        onKeyEdge = Color(0xFFFBFAF6),
    )

    val DarkPalette = BauspielPalette(
        page = Color(0xFF161616),
        ink = Color(0xFFFBFAF6),
        ink2 = Color(0xFFEDEAE2),
        ink3 = Color(0xFFD9D5CB),
        grey = Color(0xFFA5A29A),
        soft = Color(0xFF302F2B),
        soft2 = Color(0xFF3B3A36),
        soft3 = Color(0xFF474641),
        edge = Color(0xFF7F7C75),
        onInk = Color(0xFF161616),
        red = Color(0xFFF0503A),
        redRim = Color(0xFFB5382A),
        blue = Color(0xFF4C7BEA),
        green = Color(0xFF45AE74),
        yellow = Color(0xFFF7CD3A),
        yellowRim = Color(0xFFC9A21F),
        yellowEdge = Color(0xFFF7CD3A),
        onYellow = Color(0xFF161616),
        keyFace = Color(0xFF474641),
        keyEdge = Color(0xFF000000),
        onKeyEdge = Color(0xFFFBFAF6),
    )

    val LightContrastPalette = BauspielPalette(
        page = Color(0xFFFBFAF6),
        ink = Color(0xFF161616),
        ink2 = Color(0xFF33322F),
        ink3 = Color(0xFF45433E),
        grey = Color(0xFF45433E),
        soft = Color(0xFFE9E5DA),
        soft2 = Color(0xFFDDD8CB),
        soft3 = Color(0xFFD0CABC),
        edge = Color(0xFF6B6962),
        onInk = Color(0xFFFBFAF6),
        red = Color(0xFFB82A19),
        redRim = Color(0xFF7A1A0E),
        blue = Color(0xFF1B46A8),
        green = Color(0xFF1F6B41),
        yellow = Color(0xFFF4C21C),
        yellowRim = Color(0xFFC99A0A),
        yellowEdge = Color(0xFF161616),
        onYellow = Color(0xFF161616),
        keyFace = Color(0xFFFBFAF6),
        keyEdge = Color(0xFF161616),
        onKeyEdge = Color(0xFFFBFAF6),
    )

    val DarkContrastPalette = BauspielPalette(
        page = Color(0xFF161616),
        ink = Color(0xFFFBFAF6),
        ink2 = Color(0xFFEDEAE2),
        ink3 = Color(0xFFD9D5CB),
        grey = Color(0xFFC9C6BE),
        soft = Color(0xFF302F2B),
        soft2 = Color(0xFF3B3A36),
        soft3 = Color(0xFF474641),
        edge = Color(0xFFA5A29A),
        onInk = Color(0xFF161616),
        red = Color(0xFFFF6B57),
        redRim = Color(0xFFC0402D),
        blue = Color(0xFF7FA2F2),
        green = Color(0xFF5FC78D),
        yellow = Color(0xFFF7CD3A),
        yellowRim = Color(0xFFC9A21F),
        yellowEdge = Color(0xFFF7CD3A),
        onYellow = Color(0xFF161616),
        keyFace = Color(0xFF474641),
        keyEdge = Color(0xFF000000),
        onKeyEdge = Color(0xFFFBFAF6),
    )

    object Radius {
        val small: Dp = 1.5.dp
        val block: Dp = 3.dp
        val large: Dp = 6.dp
        val pane: Dp = 12.dp
    }

    object Line {
        val focusRing: Dp = 2.dp
        val focusGap: Dp = 2.dp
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
        enum class Face { Label, Text }

        @Immutable
        data class Role(
            val face: Face,
            val size: TextUnit,
            val lineHeight: TextUnit,
            val trackingRatio: Float,
            val tabular: Boolean,
        )

        val display = Role(Face.Label, 40.sp, 42.sp, -0.02f, false)
        val title = Role(Face.Label, 28.sp, 32.sp, -0.02f, false)
        val heading = Role(Face.Label, 20.sp, 24.sp, 0f, false)
        val label = Role(Face.Label, 17.sp, 22.sp, 0f, false)
        val labelCompact = Role(Face.Label, 15.sp, 20.sp, 0f, false)
        val smallLabel = Role(Face.Label, 13.sp, 18.sp, 0.02f, false)
        val timer = Role(Face.Label, 17.sp, 22.sp, 0f, true)
        val wordsLarge = Role(Face.Text, 28.sp, 36.sp, 0f, false)
        val words = Role(Face.Text, 20.sp, 28.sp, 0f, false)
        val wordsSmall = Role(Face.Text, 17.sp, 26.sp, 0f, false)
        val body = Role(Face.Text, 17.sp, 22.sp, 0f, false)
        val note = Role(Face.Text, 15.sp, 20.sp, 0f, false)
        val meta = Role(Face.Text, 13.sp, 18.sp, 0f, true)
    }

    object Motion {
        object Curves {
            val pressIn: Easing = CubicBezierEasing(0.2f, 0f, 0f, 1f)
            val spring: Easing = CubicBezierEasing(0.34f, 1.4f, 0.64f, 1f)
            val out: Easing = CubicBezierEasing(0.2f, 0.8f, 0.2f, 1f)
            val ease: Easing = CubicBezierEasing(0.25f, 0.1f, 0.25f, 1f)
        }

        object Ms {
            const val press: Int = 90
            const val release: Int = 150
            const val quick: Int = 140
            const val slide: Int = 150
            const val move: Int = 220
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
