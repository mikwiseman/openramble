package com.waiwai.openramble.ui.screens

import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.waiwai.openramble.R
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.model.Wording
import com.waiwai.openramble.system.Clipboard
import com.waiwai.openramble.ui.components.BauspielSegment
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.QuietButton
import com.waiwai.openramble.ui.components.SoftButton
import com.waiwai.openramble.ui.components.isolated
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle
import java.io.File
import java.io.IOException

/** The same on every device and in every language: the Mac and the iPhone read this file and this link. */
private const val EXPORT_FILE_NAME = "OpenRamble Dictionary.json"
private const val LINK_PLACEHOLDER = "openramble://dictionary?v=1&z=..."

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WordsScreen(
    wordBook: WordBook,
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val context = LocalContext.current
    val resources = context.resources
    val entries by wordBook.entries.collectAsState()
    val snippets by wordBook.snippets.collectAsState()

    var tab by rememberSaveable { mutableIntStateOf(0) } // 0 = words, 1 = snippets
    var written by rememberSaveable { mutableStateOf("") }
    var spoken by rememberSaveable { mutableStateOf("") }
    var trigger by rememberSaveable { mutableStateOf("") }
    var expansion by rememberSaveable { mutableStateOf("") }
    var statusMessage by rememberSaveable { mutableStateOf<String?>(null) }
    var showLinkImport by rememberSaveable { mutableStateOf(false) }
    var linkText by rememberSaveable { mutableStateOf("") }

    val importPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        runCatching {
            val raw = context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                ?: throw IOException()
            statusMessage = Wording.dictionarySummary(resources, wordBook.mergeJson(raw))
        }.onFailure { err ->
            statusMessage = Wording.dictionaryProblem(resources, err, R.string.dictionary_import_failed)
        }
    }

    fun exportDictionaryFile() {
        runCatching {
            val dir = File(context.cacheDir, "exports").apply { mkdirs() }
            val file = File(dir, EXPORT_FILE_NAME)
            file.writeText(wordBook.exportJson())
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(intent, resources.getString(R.string.words_export_title)))
        }.onFailure {
            statusMessage = resources.getString(R.string.dictionary_export_failed)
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
                contentDesc = stringResource(R.string.action_back),
                onClick = onBack,
            )
            Text(
                text = labelResource(R.string.words_title),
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
                options = listOf(
                    stringResource(R.string.words_tab_words, entries.size),
                    stringResource(R.string.words_tab_snippets, snippets.size),
                ),
                selectedIndex = tab,
                onSelect = { tab = it },
            )

            if (tab == 0) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    FieldBlock(
                        value = written,
                        onValueChange = { written = it },
                        placeholder = stringResource(R.string.words_written_placeholder),
                    )
                    FieldBlock(
                        value = spoken,
                        onValueChange = { spoken = it },
                        placeholder = stringResource(R.string.words_spoken_placeholder),
                    )
                    SoftButton(
                        text = stringResource(R.string.words_add_word),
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
                        placeholder = stringResource(R.string.words_trigger_placeholder),
                    )
                    FieldBlock(
                        value = expansion,
                        onValueChange = { expansion = it },
                        placeholder = stringResource(R.string.words_expansion_placeholder),
                        singleLine = false,
                    )
                    SoftButton(
                        text = stringResource(R.string.words_add_snippet),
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

            // Mac / iPhone zero-cloud sync actions. They wrap, so a longer language loses none of them.
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                QuietButton(
                    text = stringResource(R.string.words_import_json),
                    onClick = { importPicker.launch(arrayOf("application/json", "text/plain", "*/*")) },
                )
                QuietButton(
                    text = stringResource(R.string.words_paste_link),
                    onClick = { showLinkImport = true },
                )
                if (entries.isNotEmpty() || snippets.isNotEmpty()) {
                    QuietButton(text = stringResource(R.string.words_export), onClick = { exportDictionaryFile() })
                    QuietButton(
                        text = stringResource(R.string.words_copy_link),
                        onClick = {
                            Clipboard.copy(context, wordBook.exportSyncLink())
                            statusMessage = resources.getString(R.string.words_link_copied)
                        },
                    )
                }
            }

            statusMessage?.let { msg ->
                Text(
                    text = msg,
                    style = Bauspiel.Typography.note.textStyle(),
                    color = palette.ink,
                )
            }

            HorizontalDivider(thickness = 1.dp, color = palette.divider)

            if (tab == 0) {
                if (entries.isEmpty()) {
                    Text(
                        text = stringResource(R.string.words_empty_words),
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
                                    style = Bauspiel.Typography.words.contentStyle(),
                                    color = palette.ink,
                                )
                                if (!entry.spoken.equals(entry.written, ignoreCase = true)) {
                                    Text(
                                        text = stringResource(R.string.words_heard_as, isolated(entry.spoken)),
                                        style = Bauspiel.Typography.note.textStyle(),
                                        color = palette.grey,
                                    )
                                }
                            }
                            IconBlock(
                                iconRes = R.drawable.bs_ic_close_16,
                                contentDesc = stringResource(R.string.words_remove, entry.written),
                                tint = palette.grey,
                                onClick = { wordBook.removeWord(entry.id) },
                            )
                        }
                        HorizontalDivider(thickness = 1.dp, color = palette.divider)
                    }
                }
            } else {
                if (snippets.isEmpty()) {
                    Text(
                        text = stringResource(R.string.words_empty_snippets),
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
                                    text = stringResource(R.string.words_snippet_phrase, isolated(snippet.trigger)),
                                    style = Bauspiel.Typography.label.textStyle(),
                                    color = palette.ink,
                                )
                                Text(
                                    text = snippet.expansion,
                                    style = Bauspiel.Typography.note.contentStyle(),
                                    color = palette.grey,
                                    maxLines = 3,
                                )
                            }
                            IconBlock(
                                iconRes = R.drawable.bs_ic_close_16,
                                contentDesc = stringResource(R.string.words_remove, snippet.trigger),
                                tint = palette.grey,
                                onClick = { wordBook.removeSnippet(snippet.id) },
                            )
                        }
                        HorizontalDivider(thickness = 1.dp, color = palette.divider)
                    }
                }
            }

            Spacer(Modifier.height(24.dp))
        }
    }

    if (showLinkImport) {
        AlertDialog(
            onDismissRequest = { showLinkImport = false },
            containerColor = palette.card,
            title = {
                Text(
                    labelResource(R.string.words_import_link_title),
                    style = Bauspiel.Typography.heading.textStyle(),
                    color = palette.ink,
                )
            },
            text = {
                FieldBlock(
                    value = linkText,
                    onValueChange = { linkText = it },
                    placeholder = isolated(LINK_PLACEHOLDER),
                    singleLine = false,
                )
            },
            confirmButton = {
                InkButton(
                    text = stringResource(R.string.action_import),
                    enabled = linkText.trim().isNotEmpty(),
                    onClick = {
                        runCatching {
                            val result = wordBook.mergeSyncLink(linkText.trim())
                            statusMessage = Wording.dictionarySummary(resources, result)
                            linkText = ""
                            showLinkImport = false
                        }.onFailure { err ->
                            statusMessage =
                                Wording.dictionaryProblem(resources, err, R.string.dictionary_link_unreadable)
                            showLinkImport = false
                        }
                    },
                )
            },
            dismissButton = {
                QuietButton(text = stringResource(R.string.action_cancel), onClick = { showLinkImport = false })
            },
        )
    }
}
