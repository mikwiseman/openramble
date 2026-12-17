package com.waiwai.openramble.ui.screens

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle

private val welcomeBars: List<Pair<Int, Boolean>> = listOf(
    14 to false, 22 to false, 12 to false, 26 to false, 16 to false,
    10 to false, 20 to false, 14 to false, 24 to false, 16 to false,
    36 to true, 56 to true, 42 to true, 26 to true, 66 to true, 50 to true, 22 to true, 60 to true, 44 to true,
    16 to false, 24 to false, 14 to false, 20 to false, 12 to false,
    26 to false, 16 to false, 22 to false, 12 to false, 16 to false,
)

/**
 * Screen 1 picture (`android-06-welcome.png`): live-red center bars ("you")
 * framed by faint room bars ("around you") over a soft radial glow.
 */
@Composable
internal fun WelcomeWaveformPicture(modifier: Modifier = Modifier) {
    val palette = BauspielPaletteCurrent
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = modifier.fillMaxWidth(),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .width(240.dp)
                .height(88.dp),
        ) {
            Canvas(modifier = Modifier.matchParentSize()) {
                drawCircle(
                    brush = Brush.radialGradient(
                        colors = listOf(palette.live.copy(alpha = 0.14f), Color.Transparent),
                        center = Offset(size.width / 2f, size.height / 2f),
                        radius = size.width * 0.45f,
                    ),
                )
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                welcomeBars.forEach { (heightDp, isYou) ->
                    Box(
                        modifier = Modifier
                            .width(3.dp)
                            .height(heightDp.dp)
                            .background(if (isYou) palette.live else palette.soft3, CircleShape),
                    )
                }
            }
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.widthIn(max = 280.dp).fillMaxWidth(),
        ) {
            Text(
                text = stringResource(R.string.first_run_wave_around),
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
            )
            Spacer(Modifier.weight(1f))
            Text(
                text = stringResource(R.string.first_run_wave_you),
                style = Bauspiel.Typography.smallLabel.textStyle(),
                color = palette.live,
            )
            Spacer(Modifier.weight(1f))
            Text(
                text = stringResource(R.string.first_run_wave_around),
                style = Bauspiel.Typography.meta.textStyle(),
                color = palette.grey,
            )
        }
    }
}
