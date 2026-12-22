package com.waiwai.openramble.ui.screens

import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.Asking
import com.waiwai.openramble.model.DeviceEvent
import com.waiwai.openramble.model.DevicesTrouble
import com.waiwai.openramble.model.DevicesView
import com.waiwai.openramble.model.OtherDevice
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.system.NetworkAccess
import com.waiwai.openramble.ui.components.BauspielSign
import com.waiwai.openramble.ui.components.Beside
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.SignView
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.isolated
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle

/**
 * The person's own devices, which keep one dictionary and one set of numbers.
 * Adding one takes three steps: choose it, compare six digits, done.
 */
@Composable
fun DevicesScreen(
    view: DevicesView,
    access: NetworkAccess,
    tell: (DeviceEvent) -> Unit,
    onAskForNetwork: () -> Unit,
    onOpenAppSettings: () -> Unit,
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    // The phone says its name to others only while this page is open.
    DisposableEffect(Unit) { onDispose { tell(DeviceEvent.Adding(false)) } }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            IconBlock(
                iconRes = R.drawable.bs_il_back,
                contentDesc = stringResource(R.string.action_back),
                onClick = onBack,
            )
            Text(
                text = labelResource(R.string.devices_title),
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                modifier = Modifier
                    .weight(1f)
                    .padding(start = 12.dp),
            )
        }

        val add = stringResource(R.string.devices_add)
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            val asking = view.asking
            if (asking != null) {
                Question(asking) { same -> tell(DeviceEvent.Compared(same)) }
                return@Column
            }
            Text(
                text = if (view.adding) stringResource(R.string.devices_looking, add) else stringResource(R.string.devices_note),
                style = Bauspiel.Typography.note.textStyle(),
                color = palette.grey,
            )
            if (view.adding) {
                Rows(view.nearby, R.string.devices_connect, under = { null }) { tell(DeviceEvent.Add(it.id)) }
            } else {
                Rows(
                    view.devices,
                    R.string.devices_forget,
                    under = { it.met?.let { met -> stringResource(R.string.devices_synced, Wording.moment(context, met)) } },
                ) { tell(DeviceEvent.Forget(it.id)) }
            }
            when (access) {
                NetworkAccess.ALLOWED -> view.problem?.let { Problem(wordsFor(it)) }
                NetworkAccess.NOT_ASKED -> Text(
                    text = stringResource(R.string.devices_network_asks),
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.grey,
                )
                NetworkAccess.DENIED -> {
                    Problem(R.string.devices_network_denied)
                    SoftButton(text = stringResource(R.string.action_allow), onClick = onOpenAppSettings)
                }
            }
            if (view.adding) {
                SoftButton(text = stringResource(R.string.action_cancel), onClick = { tell(DeviceEvent.Adding(false)) })
            } else {
                InkButton(
                    text = add,
                    onClick = { if (access == NetworkAccess.ALLOWED) tell(DeviceEvent.Adding(true)) else onAskForNetwork() },
                )
            }
        }
    }
}

@Composable
private fun Rows(
    devices: List<OtherDevice>,
    @StringRes action: Int,
    under: @Composable (OtherDevice) -> String?,
    onAct: (OtherDevice) -> Unit,
) {
    if (devices.isEmpty()) return
    val palette = BauspielPaletteCurrent
    Column {
        devices.forEach { device ->
            Beside(
                gap = 12.dp,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 10.dp),
                words = {
                    Column {
                        Text(
                            text = device.name,
                            style = Bauspiel.Typography.words.contentStyle(),
                            color = palette.ink,
                        )
                        under(device)?.let {
                            Text(text = it, style = Bauspiel.Typography.note.textStyle(), color = palette.grey)
                        }
                    }
                },
            ) {
                val label = stringResource(action)
                SoftButton(
                    text = label,
                    onClick = { onAct(device) },
                    modifier = Modifier.semantics { contentDescription = "$label: ${device.name}" },
                )
            }
            HorizontalDivider(thickness = 1.dp, color = palette.divider)
        }
    }
}

/** Six digits, the same on both screens, and the one question about them. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Question(asking: Asking, onAnswer: (Boolean) -> Unit) {
    val palette = BauspielPaletteCurrent
    Column(
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = Modifier
            .padding(top = 8.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        Text(
            text = stringResource(
                if (asking.waits) R.string.devices_waiting else R.string.devices_compare,
                isolated(asking.name),
            ),
            style = Bauspiel.Typography.body.textStyle(),
            color = palette.ink,
        )
        Text(
            text = isolated(asking.digits.chunked(3).joinToString(" ")),
            style = Bauspiel.Typography.display.textStyle(),
            color = palette.ink,
            // One digit after another, not "four hundred and eighty-two thousand".
            modifier = Modifier.semantics { contentDescription = asking.digits.toList().joinToString(" ") },
        )
        if (!asking.waits) {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                InkButton(text = stringResource(R.string.devices_same), onClick = { onAnswer(true) })
                SoftButton(text = stringResource(R.string.devices_different), onClick = { onAnswer(false) })
            }
        }
    }
}

@StringRes
private fun wordsFor(trouble: DevicesTrouble): Int = when (trouble) {
    DevicesTrouble.NO_NETWORK -> R.string.devices_no_network
    DevicesTrouble.DIFFERED -> R.string.devices_differed
    DevicesTrouble.NEEDS_UPDATE -> R.string.devices_needs_update
    DevicesTrouble.LOST -> R.string.devices_lost
}

@Composable
private fun Problem(@StringRes words: Int) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        SignView(BauspielSign.NEEDS_YOU, size = 18.dp)
        Text(
            text = stringResource(words),
            style = Bauspiel.Typography.body.textStyle(),
            color = BauspielPaletteCurrent.ink,
        )
    }
}
