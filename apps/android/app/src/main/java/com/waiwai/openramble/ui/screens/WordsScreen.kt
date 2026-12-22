package com.waiwai.openramble.ui.screens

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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.ui.components.BauspielSegment
import com.waiwai.openramble.ui.components.FieldBlock
import com.waiwai.openramble.ui.components.IconBlock
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.isolated
import com.waiwai.openramble.ui.components.labelResource
import com.waiwai.openramble.ui.theme.Bauspiel
import com.waiwai.openramble.ui.theme.BauspielPaletteCurrent
import com.waiwai.openramble.ui.theme.contentStyle
import com.waiwai.openramble.ui.theme.textStyle

@Composable
fun WordsScreen(
    wordBook: WordBook,
    onBack: () -> Unit,
) {
    val palette = BauspielPaletteCurrent
    val entries by wordBook.entries.collectAsState()
    val snippets by wordBook.snippets.collectAsState()

    var tab by rememberSaveable { mutableIntStateOf(0) } // 0 = words, 1 = snippets
    var written by rememberSaveable { mutableStateOf("") }
    var spoken by rememberSaveable { mutableStateOf("") }
    var trigger by rememberSaveable { mutableStateOf("") }
    var expansion by rememberSaveable { mutableStateOf("") }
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
                options = listOf(stringResource(R.string.words_tab_words), stringResource(R.string.words_tab_snippets)),
                selectedIndex = tab,
                onSelect = { tab = it },
            )

            if (tab == 0) {
                NewEntry(
                    first = written,
                    onFirst = { written = it },
                    firstHint = stringResource(R.string.words_written_placeholder),
                    second = spoken,
                    onSecond = { spoken = it },
                    secondHint = stringResource(R.string.words_spoken_placeholder),
                    action = stringResource(R.string.words_add_word),
                    enabled = written.isNotBlank(),
                    onAdd = {
                        if (wordBook.add(spoken = spoken, written = written)) {
                            written = ""
                            spoken = ""
                        }
                    },
                )
            } else {
                NewEntry(
                    first = trigger,
                    onFirst = { trigger = it },
                    firstHint = stringResource(R.string.words_trigger_placeholder),
                    second = expansion,
                    onSecond = { expansion = it },
                    secondHint = stringResource(R.string.words_expansion_placeholder),
                    secondLines = 4,
                    action = stringResource(R.string.words_add_snippet),
                    enabled = trigger.isNotBlank() && expansion.isNotEmpty(),
                    onAdd = {
                        if (wordBook.addSnippet(trigger = trigger, expansion = expansion)) {
                            trigger = ""
                            expansion = ""
                        }
                    },
                )
            }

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
}

/** The two lines of a new word or snippet, and the button that keeps it. */
@Composable
private fun NewEntry(
    first: String,
    onFirst: (String) -> Unit,
    firstHint: String,
    second: String,
    onSecond: (String) -> Unit,
    secondHint: String,
    action: String,
    enabled: Boolean,
    onAdd: () -> Unit,
    secondLines: Int = 1,
) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        FieldBlock(value = first, onValueChange = onFirst, placeholder = firstHint)
        FieldBlock(value = second, onValueChange = onSecond, placeholder = secondHint, singleLine = secondLines == 1, maxLines = secondLines)
        InkButton(text = action, enabled = enabled, onClick = onAdd, modifier = Modifier.align(Alignment.End))
    }
}
