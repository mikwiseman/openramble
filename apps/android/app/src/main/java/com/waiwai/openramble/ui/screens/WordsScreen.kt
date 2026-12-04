package com.waiwai.openramble.ui.screens

import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.waiwai.openramble.R
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.Clipboard
import com.waiwai.openramble.ui.components.BauspielSegment
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.textStyle
import java.io.File

@Composable
fun WordsScreen(
    wordBook: WordBook,
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val entries by wordBook.entries.collectAsState()
    val snippets by wordBook.snippets.collectAsState()

    var tab by remember { mutableIntStateOf(0) } // 0 = words, 1 = snippets
    var written by remember { mutableStateOf("") }
    var spoken by remember { mutableStateOf("") }
    var trigger by remember { mutableStateOf("") }
    var expansion by remember { mutableStateOf("") }
    var statusMessage by remember { mutableStateOf<String?>(null) }
    var showLinkImport by remember { mutableStateOf(false) }
    var linkText by remember { mutableStateOf("") }

    val importPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        runCatching {
            val raw = context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                ?: error("Could not read file.")
            val res = wordBook.mergeJson(raw)
            statusMessage = res.summary()
        }.onFailure { err ->
            statusMessage = err.message ?: "Could not import dictionary."
        }
    }

    fun exportDictionaryFile() {
        runCatching {
            val dir = File(context.cacheDir, "exports").apply { mkdirs() }
            val file = File(dir, "OpenRamble Dictionary.json")
            file.writeText(wordBook.exportJson())
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(intent, "Export OpenRamble Dictionary"))
        }.onFailure {
            statusMessage = "Could not export dictionary."
        }
    }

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
                iconRes = R.drawable.bs_ic_back,
                contentDesc = "Back",
                onClick = onBack,
            )
            Text(
                text = "your words",
                style = Bauspiel.Typography.title.textStyle(),
                color = palette.ink,
                modifier = Modifier
                    .weight(1f)
                    .padding(start = 12.dp),
            )
        }

        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            BauspielSegment(
                options = listOf("words (${entries.size})", "snippets (${snippets.size})"),
                selectedIndex = tab,
                onSelect = { tab = it },
            )

            if (tab == 0) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    FieldBlock(
                        value = written,
                        onValueChange = { written = it },
                        placeholder = "Write it this way (e.g. OpenRamble)",
                    )
                    FieldBlock(
                        value = spoken,
                        onValueChange = { spoken = it },
                        placeholder = "Heard as (optional, e.g. open ramble)",
                    )
                    SoftButton(
                        text = "add word",
                        enabled = written.trim().isNotEmpty(),
                        onClick = {
                            if (wordBook.add(spoken = spoken, written = written)) {
                                written = ""
                                spoken = ""
                                statusMessage = null
                            }
                        },
                    )
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    FieldBlock(
                        value = trigger,
                        onValueChange = { trigger = it },
                        placeholder = "Say this phrase (e.g. my calendar)",
                    )
                    FieldBlock(
                        value = expansion,
                        onValueChange = { expansion = it },
                        placeholder = "Insert exact text or link",
                        singleLine = false,
                    )
                    SoftButton(
                        text = "add snippet",
                        enabled = trigger.trim().isNotEmpty() && expansion.isNotEmpty(),
                        onClick = {
                            if (wordBook.addSnippet(trigger = trigger, expansion = expansion)) {
                                trigger = ""
                                expansion = ""
                                statusMessage = null
                            }
                        },
                    )
                }
            }

            // Mac / iPhone zero-cloud sync actions
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                QuietButton(
                    text = "import json",
                    onClick = { importPicker.launch(arrayOf("application/json", "text/plain", "*/*")) },
                )
                QuietButton(
                    text = "paste link",
                    onClick = { showLinkImport = true },
                )
                if (entries.isNotEmpty() || snippets.isNotEmpty()) {
                    QuietButton(text = "export", onClick = { exportDictionaryFile() })
                }
            }
            if (entries.isNotEmpty() || snippets.isNotEmpty()) {
                QuietButton(
                    text = "copy openramble:// sync link",
                    onClick = {
                        Clipboard.copy(context, wordBook.exportSyncLink())
                        statusMessage = "Sync link copied."
                    },
                )
            }

            statusMessage?.let { msg ->
                Text(
                    text = msg,
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.ink,
                )
            }

            HorizontalDivider(thickness = 0.5.dp, color = palette.soft)

            if (tab == 0) {
                if (entries.isEmpty()) {
                    Text(
                        text = "Names, acronyms, and project terms you add here stay on this phone and guide recognition.",
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                    )
                } else {
                    entries.asReversed().forEach { entry ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 6.dp),
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = entry.written,
                                    style = Bauspiel.Typography.words.textStyle(),
                                    color = palette.ink,
                                )
                                if (!entry.spoken.equals(entry.written, ignoreCase = true)) {
                                    Text(
                                        text = "heard as “${entry.spoken}”",
                                        style = Bauspiel.Typography.note.textStyle(),
                                        color = palette.grey,
                                    )
                                }
                            }
                            IconBlock(
                                iconRes = R.drawable.bs_ic_close_16,
                                contentDesc = "Remove ${entry.written}",
                                tint = palette.grey,
                                onClick = { wordBook.removeWord(entry.id) },
                            )
                        }
                        HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
                    }
                }
            } else {
                if (snippets.isEmpty()) {
                    Text(
                        text = "Voice snippets expand a short spoken trigger into an exact link, address, or template.",
                        style = Bauspiel.Typography.note.textStyle(),
                        color = palette.grey,
                    )
                } else {
                    snippets.asReversed().forEach { snippet ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 6.dp),
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = "“${snippet.trigger}”",
                                    style = Bauspiel.Typography.label.textStyle(),
                                    color = palette.ink,
                                )
                                Text(
                                    text = snippet.expansion,
                                    style = Bauspiel.Typography.note.textStyle(),
                                    color = palette.grey,
                                    maxLines = 3,
                                )
                            }
                            IconBlock(
                                iconRes = R.drawable.bs_ic_close_16,
                                contentDesc = "Remove ${snippet.trigger}",
                                tint = palette.grey,
                                onClick = { wordBook.removeSnippet(snippet.id) },
                            )
                        }
                        HorizontalDivider(thickness = 0.5.dp, color = palette.soft)
                    }
                }
            }

            Spacer(Modifier.height(24.dp))
        }
    }

    if (showLinkImport) {
        AlertDialog(
            onDismissRequest = { showLinkImport = false },
            containerColor = palette.page,
            title = {
                Text(
                    "import sync link",
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                FieldBlock(
                    value = linkText,
                    onValueChange = { linkText = it },
                    placeholder = "openramble://dictionary?v=1&z=...",
                    singleLine = false,
                )
            },
            confirmButton = {
                InkButton(
                    text = "import",
                    enabled = linkText.trim().isNotEmpty(),
                    onClick = {
                        runCatching {
                            val res = wordBook.mergeSyncLink(linkText.trim())
                            statusMessage = res.summary()
                            linkText = ""
                            showLinkImport = false
                        }.onFailure { err ->
                            statusMessage = err.message ?: "Invalid sync link."
                            showLinkImport = false
                        }
                    },
                )
            },
            dismissButton = {
                QuietButton(text = "cancel", onClick = { showLinkImport = false })
            },
        )
    }
}
