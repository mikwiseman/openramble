package com.waiwai.openramble.ui.screens

import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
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
import com.waiwai.openramble.ui.components.PAGE_EDGE
import com.waiwai.openramble.ui.components.PageBar
import com.waiwai.openramble.ui.components.PageTitle
import com.waiwai.openramble.ui.components.InkButton
import com.waiwai.openramble.ui.components.WholeWords
import com.waiwai.openramble.ui.components.endsAtEdge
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
            .background(palette.sheet)
            .statusBarsPadding()
            .navigationBarsPadding()
            .imePadding(),
    ) {
        PageBar(onBack) { PageTitle(labelResource(R.string.words_title)) }

        LazyColumn(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            contentPadding = PaddingValues(horizontal = PAGE_EDGE, vertical = 8.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "tabs") {
                BauspielSegment(
                    options = listOf(stringResource(R.string.words_tab_words), stringResource(R.string.words_tab_snippets)),
                    selectedIndex = tab,
                    onSelect = { tab = it },
                )
            }

            if (tab == 0) {
                item(key = "new-word") {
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
                }
                if (entries.isEmpty()) item(key = "no-words") { NoneYet(R.string.words_empty_words) }
                items(entries.asReversed(), key = { it.id }, contentType = { "word" }) { entry ->
                    Entry(contentDesc = stringResource(R.string.words_remove, entry.written), onRemove = { wordBook.removeWord(entry.id) }) {
                        WholeWords(
                            text = entry.written,
                            style = Bauspiel.Typography.words.contentStyle(),
                            color = palette.ink,
                        )
                        if (!entry.spoken.equals(entry.written, ignoreCase = true)) {
                            Text(
                                text = stringResource(R.string.words_heard_as, isolated(entry.spoken)),
                                style = Bauspiel.Typography.note.textStyle(),
                                color = palette.secondary,
                            )
                        }
                    }
                }
            } else {
                item(key = "new-snippet") {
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
                if (snippets.isEmpty()) item(key = "no-snippets") { NoneYet(R.string.words_empty_snippets) }
                items(snippets.asReversed(), key = { it.id }, contentType = { "snippet" }) { snippet ->
                    Entry(contentDesc = stringResource(R.string.words_remove, snippet.trigger), onRemove = { wordBook.removeSnippet(snippet.id) }) {
                        WholeWords(
                            text = stringResource(R.string.words_snippet_phrase, isolated(snippet.trigger)),
                            style = Bauspiel.Typography.words.textStyle(),
                            color = palette.ink,
                        )
                        Text(
                            text = snippet.expansion,
                            style = Bauspiel.Typography.note.contentStyle(),
                            color = palette.secondary,
                            maxLines = 3,
                        )
                    }
                }
            }

            item(key = "end") { Spacer(Modifier.height(24.dp)) }
        }
    }
}

@Composable
private fun NoneYet(@StringRes text: Int) = Text(
    text = stringResource(text),
    style = Bauspiel.Typography.note.textStyle(),
    color = BauspielPaletteCurrent.secondary,
)

/** One word or snippet, the mark that removes it, and the line under it. */
@Composable
private fun Entry(contentDesc: String, onRemove: () -> Unit, words: @Composable ColumnScope.() -> Unit) = Column(
    verticalArrangement = Arrangement.spacedBy(16.dp),
) {
    val palette = BauspielPaletteCurrent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 8.dp),
    ) {
        Column(modifier = Modifier.weight(1f), content = words)
        IconBlock(
            iconRes = R.drawable.bs_il_close,
            contentDesc = contentDesc,
            tint = palette.secondary,
            onClick = onRemove,
            modifier = Modifier.endsAtEdge(),
        )
    }
    HorizontalDivider(thickness = 1.dp, color = palette.hairline)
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
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        FieldBlock(value = first, onValueChange = onFirst, placeholder = firstHint)
        FieldBlock(value = second, onValueChange = onSecond, placeholder = secondHint, singleLine = secondLines == 1, maxLines = secondLines)
        InkButton(text = action, enabled = enabled, onClick = onAdd, modifier = Modifier.align(Alignment.End))
    }
}
