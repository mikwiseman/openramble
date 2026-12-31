//! The full path from recognized text to what the person sees.
//!
//! Ported from `TextPipeline.swift`.
//!
//! # Stage table
//!
//! The order is fixed and checked by golden tests at every boundary:
//!
//! | # | Stage | What it does |
//! |---|---|---|
//! | 0 | pauses | a full stop written for a pause inside a sentence goes; letters said one by one become an abbreviation; split "to day" / "to night" / "to morrow" join in English; a paragraph mark becomes a blank line in prose, a space elsewhere |
//! | 1 | command parser | splits off the trailing command — before any replacement, or the dictionary would touch it |
//! | 2 | dictionary: exact pass | literal entries, with case endings |
//! | 3 | span detection | the first computation of protected pieces |
//! | 4 | dictionary: phonetic pass | guesses — outside spans only |
//! | 4.5 | dictionary: name spelling | a name the recognizer spelled its own way ("anti-gravity", "test flight") — outside spans only |
//! | 4.6 | context-gated term pack | built-in AI & developer pack + English phonetic near-misses gated on surrounding evidence |
//! | 5 | Clean Verbatim | deletes hesitations, hedges, stutters, spoken corrections — never rewords; spans are atomic |
//! | 5.5 | spoken punctuation | Russian marks said aloud: "запятая" → ",", "новая строка" → line break in prose; not in terminals or code editors |
//! | 6 | written forms | a spoken e-mail address or link as written: "at" → "@", "slash" → "/"; a Russian number in digits: "сорок пять" → "45"; spans untouched |
//! | 7 | typography fold | twelve characters, outside spans |
//! | 8 | polisher | spaces, punctuation, first letter — outside spans |
//! | 8.1 | names | everyday apps: "in telegram" → "in Telegram" where the ordinary word can't be meant |
//! | 8.2 | ё | "еще" → "ещё" where a Russian word is never written with е; taught words and spans untouched |
//! | 8.3 | tone | apply the selected casing and punctuation profile |
//! | 8.5 | voice snippets | expand saved triggers verbatim |
//! | 8.6 | short Russian phrases | infer missing marks and capitals outside saved text |
//! | 9 | materialize the newline | strictly last: the polisher trims `\n` |
//!
//! The key to the whole protection model: **the exact pass runs before spans
//! exist at all**. That is the rule "a person's stated will outranks span
//! protection" — no separate precedence rule needs writing, because the order
//! *is* the rule.

use std::collections::HashSet;

use crate::change_of_mind;
use crate::clean;
use crate::context_gate::{
    self, AcousticSpanScorer, AcousticVerificationConfig, AcousticVerifier, ContextAppCategory,
    DictationContext, TimedWordSpan,
};
use crate::cyrillic::is_russian_letter;
use crate::dictionary::{self, DictionaryReplacement};
use crate::everyday_names;
use crate::false_stops;
use crate::heard_names;
use crate::lists;
use crate::name_spelling;
use crate::phonetic;
use crate::polish;
use crate::pronoun;
use crate::punctuation;
use crate::snippets::{self, VoiceSnippet};
use crate::span::{self, ProtectedSpan};
use crate::spelled;
use crate::split_time;
use crate::tone::{self, ToneProfile};
use crate::typography;
use crate::written;
use crate::yo;

/// A command spoken at the end of a dictation.
///
/// "Send" at the end of a phrase is not text but an action: the person expects
/// the message to go, not the word to appear in the field.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrailingCommand {
    PressReturn,
    NewLine,
}

impl TrailingCommand {
    pub const ALL: &'static [TrailingCommand] =
        &[TrailingCommand::PressReturn, TrailingCommand::NewLine];

    /// How it gets said, in Russian and English.
    fn phrases(self) -> &'static [&'static str] {
        match self {
            TrailingCommand::PressReturn => &[
                "\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}",
                "\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{0438}\u{0442}\u{044C}",
                "\u{044D}\u{043D}\u{0442}\u{0435}\u{0440}",
                "send it",
                "press enter",
                LATIN_ENTER,
            ],
            TrailingCommand::NewLine => &[
                "\u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}",
                "\u{0441} \u{043D}\u{043E}\u{0432}\u{043E}\u{0439} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0438}",
                "new line",
            ],
        }
    }
}

/// The Russian "энтер" as the recognizer often writes it. Alone it is a command
/// only after Russian words. It stands behind "press enter", which ends in it.
const LATIN_ENTER: &str = "enter";

/// What the parser made of the dictation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedCommand {
    pub text: String,
    pub command: Option<TrailingCommand>,
}

/// Split a trailing command off the text.
///
/// Only the very tail of the phrase is parsed: "\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}" in the middle of a
/// sentence is an ordinary word, not a command.
pub fn parse_trailing_command(text: &str) -> ParsedCommand {
    let trimmed = text.trim_matches(|c: char| c.is_whitespace()).to_string();
    if trimmed.is_empty() {
        return ParsedCommand {
            text: trimmed,
            command: None,
        };
    }

    const PUNCTUATION: &str = ".!?,;: ";
    let stripped_tail: Vec<char> = trimmed
        .to_lowercase()
        .trim_matches(|c: char| PUNCTUATION.contains(c))
        .chars()
        .collect();

    for &command in TrailingCommand::ALL {
        for phrase in command.phrases() {
            let phrase_chars: Vec<char> = phrase.chars().collect();
            if !ends_with(&stripped_tail, &phrase_chars) {
                continue;
            }

            // “Send it?” is a question. “Ready? Send it.” still submits.
            if command == TrailingCommand::PressReturn
                && trimmed
                    .chars()
                    .rev()
                    .take_while(|&c| PUNCTUATION.contains(c))
                    .any(|c| c == '?')
            {
                return ParsedCommand {
                    text: trimmed,
                    command: None,
                };
            }

            // The command has to be a separate word, not the tail of another one.
            // Any whitespace sets it apart: after a long pause in prose the
            // paragraph mark has already become a blank line.
            let cutoff = stripped_tail.len() - phrase_chars.len();
            if cutoff > 0 && !stripped_tail[cutoff - 1].is_whitespace() {
                continue;
            }

            let without_command = strip_suffix(phrase, &trimmed);
            let without_command = without_command.trim_matches(|c: char| " ,;:".contains(c));
            if *phrase == LATIN_ENTER && !without_command.chars().any(is_russian_letter) {
                continue;
            }

            // A command spoken on its own is just a word.
            //
            // There is no text left to insert, and pressing Return in somebody
            // else's window cannot be guessed at: a sent message does not come
            // back. Such a dictation used to go nowhere at all — the empty text
            // cancelled both the insertion and the keypress.
            if without_command.is_empty()
                || (command == TrailingCommand::PressReturn
                    && crate::literal::includes_ending(without_command))
            {
                return ParsedCommand {
                    text: trimmed,
                    command: None,
                };
            }

            return ParsedCommand {
                text: without_command.to_string(),
                command: Some(command),
            };
        }
    }

    ParsedCommand {
        text: trimmed,
        command: None,
    }
}

/// Marks a paragraph in recognized text: U+2029 PARAGRAPH SEPARATOR.
pub const PARAGRAPH_MARK: char = '\u{2029}';

/// Whether `text` closes with a full stop, question mark, exclamation or
/// ellipsis — what makes a trailing command its own sentence.
fn ends_sentence(text: &str) -> bool {
    text.trim_end()
        .chars()
        .last()
        .is_some_and(|c| matches!(c, '.' | '!' | '?' | '…'))
}

// An ASR stop can split “don't. Send it.” Never discard that veto,
// even if cleaning a hesitation made the ending look like a command.
fn ends_in_negation(prefix: &str) -> bool {
    let lower = prefix.to_lowercase();
    let mut words = lower
        .rsplit(|c: char| !c.is_alphabetic() && c != '\'' && c != '’')
        .filter(|word| !word.is_empty());
    match words.next() {
        Some("don't" | "don’t" | "never" | "не") => true,
        Some("not") => words.next() == Some("do"),
        _ => false,
    }
}

fn ends_with(haystack: &[char], needle: &[char]) -> bool {
    haystack.len() >= needle.len() && haystack[haystack.len() - needle.len()..] == *needle
}

/// Cut the phrase off the end of the original text.
///
/// The search runs in the string itself, not in a lowercased copy. Case folding
/// has its own length — the Turkish "\u{0130}" becomes two characters — and positions
/// found in the copy cut the original in the wrong place, up to crashing past
/// the end of it.
fn strip_suffix(phrase: &str, text: &str) -> String {
    let text_chars: Vec<char> = text.chars().collect();
    let phrase_chars: Vec<char> = phrase.chars().collect();
    if phrase_chars.is_empty() || phrase_chars.len() > text_chars.len() {
        return text.to_string();
    }

    let matches_at = |start: usize| {
        phrase_chars.iter().enumerate().all(|(offset, &expected)| {
            let actual = text_chars[start + offset];
            actual == expected || actual.to_lowercase().eq(expected.to_lowercase())
        })
    };

    for start in (0..=text_chars.len() - phrase_chars.len()).rev() {
        if matches_at(start) {
            return text_chars[..start].iter().collect();
        }
    }
    text.to_string()
}

/// Where the inserted text came from: what it was and what it became.
///
/// Two things need it: "copy verbatim", so what was said stays reachable after
/// the dictionary and polisher have worked on it, and diagnosis, which separates
/// "the dictionary did not fire" from "it fired, but the cosmetics moved".
///
/// **Deliberately not serializable.** That is not an oversight but the guarantee
/// itself — "never to disk". Writing this to a file would take a conscious
/// derive, and the test below stands next to that decision.
///
/// [`std::fmt::Display`] prints only field names and character counts, so no
/// stray interpolation into a log can carry dictated text out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Provenance {
    /// The state after the dictionary entirely, before any cosmetics.
    pub after_dictionary: String,
    /// What will be inserted.
    pub final_text: String,
    /// The final text's protected spans.
    ///
    /// They live here because learning from edits has to step around them, and
    /// it has no other honest source: it only ever sees the inserted text.
    pub spans: Vec<ProtectedSpan>,
}

impl std::fmt::Display for Provenance {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "Provenance(afterDictionary: {} chars, final: {} chars, spans: {})",
            self.after_dictionary.chars().count(),
            self.final_text.chars().count(),
            self.spans.len()
        )
    }
}

/// Text ready to insert, and what to press afterwards.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Output {
    pub text: String,
    /// What to press after inserting, if the person asked for it.
    ///
    /// A line break never appears here: it is already in the text. Pressing it
    /// would not do — Return in somebody else's window sends the message rather
    /// than breaking the line.
    pub command: Option<TrailingCommand>,
}

/// A run of the pipeline together with the origin of its text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Run {
    pub output: Output,
    pub provenance: Provenance,
}

/// The pipeline's configuration.
#[derive(Clone)]
pub struct TextPipeline {
    pub replacements: Vec<DictionaryReplacement>,
    /// Voice snippets expanded verbatim outside protected spans.
    pub snippets: Vec<VoiceSnippet>,
    /// In safe beta the spoken Send/Return command is off: one false trigger
    /// irreversibly submits the message or the form. The parser stays separately
    /// testable for an explicit mode later.
    pub allow_press_return_command: bool,
    /// Phonetic matching switch — exists so "is it worth anything on top of the
    /// acoustic prompt" can be measured.
    pub phonetic_matching: bool,
    /// "Scratch that" removes a sentence when dictating; a meeting transcript
    /// keeps what was said. See [`crate::clean`].
    pub spoken_corrections: bool,
    /// Where the text is going: prose apps get paragraph breaks, verbatim apps
    /// never receive a newline they did not ask for.
    pub mode: clean::PromptMode,
    /// Context for gated built-in pack and English phonetic candidate retrieval.
    pub context: DictationContext,
    /// Optional deterministic tone/casing profile (`None` preserves legacy output).
    pub tone_profile: Option<ToneProfile>,
}

impl Default for TextPipeline {
    fn default() -> Self {
        Self {
            replacements: Vec::new(),
            snippets: Vec::new(),
            allow_press_return_command: false,
            phonetic_matching: true,
            spoken_corrections: true,
            mode: clean::PromptMode::Verbatim,
            context: DictationContext::default(),
            tone_profile: None,
        }
    }
}

/// The words of a phrase without marks and capitals.
pub(crate) fn bare_words(phrase: &str) -> Vec<String> {
    // Match the dictionary's е/ё rule only when checking ownership.
    yo::fold(phrase)
        .split_whitespace()
        .map(|word| word.trim_matches(|c| ".,!?;:…".contains(c)).to_lowercase())
        .filter(|word| !word.is_empty())
        .collect()
}

impl TextPipeline {
    pub fn with_replacements(replacements: Vec<DictionaryReplacement>) -> Self {
        Self {
            replacements,
            ..Default::default()
        }
    }

    /// The saved phrases with a "to night" of their own, in bare words.
    fn saved_split_days(&self) -> Vec<Vec<String>> {
        let shortcuts = self
            .snippets
            .iter()
            .filter(|snippet| !snippet.expansion.is_empty())
            .map(|snippet| &snippet.trigger);
        let entries = self.replacements.iter().map(|entry| &entry.spoken);
        shortcuts
            .chain(entries)
            .map(|phrase| bare_words(phrase))
            .filter(|phrase| split_time::are_split(phrase))
            .collect()
    }

    /// A shortcut can own just part of “press enter”, or even expand to
    /// another command. Check its spoken position, never the expanded result.
    /// Ordinary case preferences leave the spoken command intact.
    fn saved_ending(
        &self,
        text: &str,
        before: &str,
        before_snippets: impl FnOnce() -> String,
    ) -> bool {
        if self.snippets.is_empty() && self.replacements.is_empty() {
            return false;
        }
        let words = bare_words;
        let spoken = words(text);
        let command = spoken.get(words(before).len()..).unwrap_or_default();
        // Only a trigger ending in a command word can cross this boundary.
        // Most dictionaries can skip replaying spelling and typography entirely.
        let candidate = |trigger: &str| {
            let key = words(trigger);
            key.last()
                .is_some_and(|last| command.contains(last))
                .then_some(key)
        };
        let entries: Vec<_> = self
            .replacements
            .iter()
            .filter_map(|r| {
                candidate(&r.spoken).filter(|_| r.spoken.to_lowercase() != r.written.to_lowercase())
            })
            .collect();
        let snippets: Vec<_> = self
            .snippets
            .iter()
            .filter(|s| !s.expansion.is_empty())
            .filter_map(|s| candidate(&s.trigger))
            .collect();
        if entries.is_empty() && snippets.is_empty() {
            return false;
        }
        let overlaps = |key: &[String], words: &[String]| {
            let Some((first, rest)) = key.split_first() else {
                return false;
            };
            (words.len() - command.len()..words.len()).any(|end| {
                let Some(begin) = (end + 1).checked_sub(key.len()) else {
                    return false;
                };
                // The dictionary can start at “draft” in “unsent-draft”, never in “overdraft”.
                let Some(prefix) = words[begin].strip_suffix(first.as_str()) else {
                    return false;
                };
                &words[begin + 1..end + 1] == rest
                    && prefix
                        .chars()
                        .next_back()
                        .is_none_or(|c| !c.is_alphanumeric())
            })
        };
        let claimed =
            |words: &[String]| entries.iter().chain(&snippets).any(|k| overlaps(k, words));
        if claimed(&spoken) {
            return true;
        }

        // A spelling can complete a later rule. Replay only the body, always
        // keeping the original command words so an expansion cannot supply one.
        let with_command = |body: &str| {
            let mut result = words(body);
            result.extend_from_slice(command);
            result
        };
        let spelled = dictionary::apply_exact(&self.replacements, before);
        if spelled != before && claimed(&with_command(&spelled)) {
            return true;
        }
        if snippets.is_empty() {
            return false;
        }
        // A hesitation, spoken number or spelling can complete a saved phrase.
        // Inspect exactly what reaches the snippet matcher, before it expands
        // the command into something that could itself end in “Send it”.
        let claims_command = |stage: &str| {
            let prepared = words(stage);
            !prepared.ends_with(command) || snippets.iter().any(|k| overlaps(k, &prepared))
        };
        let prepared = before_snippets();
        if claims_command(&prepared) {
            return true;
        }

        // Snippets expand once. A shortcut may leave what looks like
        // another trigger at the end. Keep the draft without expanding it again.
        let expanded =
            snippets::apply_after_spelling(&self.snippets, text, &prepared, &self.replacements);
        expanded != prepared && claims_command(&expanded)
    }

    fn transform(
        &self,
        text: &str,
        timed_words: &[TimedWordSpan],
        scorer: Option<&dyn AcousticSpanScorer>,
        acoustic_config: AcousticVerificationConfig,
    ) -> (String, String) {
        let (after_dictionary, toned, spoken_marks) =
            self.prepare_snippets(text, timed_words, scorer, acoustic_config);
        let expanded =
            snippets::apply_after_spelling(&self.snippets, text, &toned, &self.replacements);
        // Inserting a comma can break a multiword shortcut. Match it first
        // and leave expansions, dictionary edits and spoken marks alone.
        let result = if !spoken_marks
            && after_dictionary == text
            && expanded == toned
            && !matches!(
                self.context.app_category,
                ContextAppCategory::Terminal | ContextAppCategory::CodeEditor
            )
            && !matches!(
                self.tone_profile,
                Some(ToneProfile::CodeTerminal | ToneProfile::Literal)
            ) {
            crate::ru_marks::apply(expanded, text, &self.replacements)
        } else {
            expanded
        };
        (after_dictionary, result)
    }

    /// Stages 2–8.3, shared by ordinary drafts and the rare saved ending check.
    fn prepare_snippets(
        &self,
        text: &str,
        timed_words: &[TimedWordSpan],
        scorer: Option<&dyn AcousticSpanScorer>,
        acoustic_config: AcousticVerificationConfig,
    ) -> (String, String, bool) {
        // Stage 2: the exact pass — before spans exist.
        let exact = dictionary::apply_exact(&self.replacements, text);
        // Stage 3: the first span computation, over the result of the exact pass.
        let spans_after_exact = span::detect(&exact);
        // Stage 4: phonetic matching outside spans.
        // Stage 4.4: a taught Latin name the recognizer wrote in Russian letters.
        // Stage 4.5: a name in the recognizer's own spelling. It reads the
        // words the passes before it wrote, so it comes last, and it is a guess
        // like the phonetic one, so the same switch turns it off.
        // Stage 4.6: context-gated built-in pack + English phonetic candidate retrieval.
        let after_dictionary = if self.phonetic_matching {
            let phonetic = phonetic::apply(&self.replacements, &exact, &spans_after_exact);
            let mut verifier = AcousticVerifier::new(timed_words, scorer, acoustic_config);
            let heard = heard_names::apply_with_verifier(
                &self.replacements,
                &self.context.own_names,
                &phonetic,
                &span::detect(&phonetic),
                &mut verifier,
            );
            let after_name_spelling = name_spelling::apply_with_verifier(
                &self.replacements,
                &heard,
                &span::detect(&heard),
                &mut verifier,
            );
            if self.context.is_active() {
                context_gate::apply_with_verifier(
                    &self.replacements,
                    &after_name_spelling,
                    &span::detect(&after_name_spelling),
                    &self.context,
                    &mut verifier,
                )
            } else {
                after_name_spelling
            }
        } else {
            exact
        };

        // Stage 5: Clean Verbatim — it only deletes, so it cannot write a word
        // that was not said. `after_dictionary` stays the checkpoint before it.
        let protected = clean::protected_words(
            self.replacements
                .iter()
                .map(|replacement| replacement.written.as_str()),
        );
        let cleaned = clean::clean(
            &after_dictionary,
            self.spoken_corrections,
            &protected,
            self.mode,
        );

        // Stage 5.2: a day, a month or a number taken back out loud: "Tuesday,
        // no, Wednesday". After cleanup, so a hesitation does not hide the
        // correction, and before numbers are written in digits. A meeting
        // transcript keeps what was said.
        let settled = if self.spoken_corrections {
            change_of_mind::apply(&cleaned)
        } else {
            cleaned
        };

        // Stage 5.5: Russian punctuation said aloud, as marks: "запятая" ",".
        // After cleanup, so a hesitation cannot sit between a word and its mark.
        let punctuated = punctuation::apply(&settled, self.mode, self.context.app_category);

        // Stage 6: a spoken e-mail address or link in its written form, and
        // a Russian number said in words in digits. It rewrites only the
        // words of the form it matches.
        let written = written::write(&punctuated);

        // Stage 6.5: explicit spoken bullets in prose mode only.
        let listed = lists::format(&written, self.mode, &span::detect(&written));

        // Stage 7: folding typography outside spans.
        let folded = typography::fold(&listed, &span::detect(&listed));
        // Stage 8: the polisher, which recomputes spans itself. The English "I"
        // gets its capital here, with the first letter of the take.
        let spelled = polish::polish(&pronoun::capitalize(&folded));
        // Stage 8.1: names of everyday apps the recognizer left small. A
        // terminal takes commands, where "codex" is small, and whoever wants the
        // words as they were said gets them.
        let polished = if self.context.use_built_in_pack
            && self.context.app_category != ContextAppCategory::Terminal
            && self.tone_profile != Some(ToneProfile::Literal)
        {
            let taught: Vec<&str> = self
                .replacements
                .iter()
                .map(|replacement| replacement.written.as_str())
                .collect();
            everyday_names::capitalize(&spelled, &taught)
        } else {
            spelled
        };
        // Stage 8.2: ё where a Russian word is never written without it. It
        // reads the finished words: invisible characters are gone and a name
        // has its capital. Words the person taught stay as they taught them.
        // Who writes "еще" and "Вы" themselves gets them from Ramble too.
        let mut restored = if self.context.leaves_yo_out {
            polished
        } else {
            let taught = yo::taught_words(
                self.replacements
                    .iter()
                    .map(|replacement| replacement.written.as_str()),
            );
            yo::restore(&polished, &taught)
        };
        if self.context.writes_you_large {
            restored = yo::with_large_you(&restored);
        }
        // Stage 8.3: deterministic tone & casing profile (zero-LLM), before
        // voice snippets so snippet expansions stay verbatim.
        let toned = if let Some(profile) = self.tone_profile {
            tone::apply(&restored, profile, &span::detect(&restored))
        } else {
            restored
        };
        (after_dictionary, toned, punctuated != settled)
    }

    pub fn process(&self, recognized: &str) -> Output {
        self.run(recognized).output
    }

    pub fn process_with_acoustic(
        &self,
        recognized: &str,
        timed_words: &[TimedWordSpan],
        scorer: Option<&dyn AcousticSpanScorer>,
    ) -> Output {
        self.run_with_acoustic(recognized, timed_words, scorer)
            .output
    }

    /// The same, with a record of where the text came from.
    ///
    /// Provenance is built **unconditionally** — it depends on no user setting.
    /// There is one path: `process` calls `run` and discards the record, so a
    /// "branch without provenance" does not exist in the product.
    pub fn run(&self, recognized: &str) -> Run {
        self.run_with_acoustic_config(recognized, &[], None, AcousticVerificationConfig::default())
    }

    /// Run the pipeline with optional acoustic span verification against the
    /// recognizer's cached single-segment encoder frames. Timings with no
    /// scorer indicate that a pause displaced the take. Use `run` for text alone.
    pub fn run_with_acoustic(
        &self,
        recognized: &str,
        timed_words: &[TimedWordSpan],
        scorer: Option<&dyn AcousticSpanScorer>,
    ) -> Run {
        self.run_with_acoustic_config(
            recognized,
            timed_words,
            scorer,
            AcousticVerificationConfig::default(),
        )
    }

    /// Run the pipeline with an explicit acoustic verification configuration.
    pub fn run_with_acoustic_config(
        &self,
        recognized: &str,
        timed_words: &[TimedWordSpan],
        scorer: Option<&dyn AcousticSpanScorer>,
        acoustic_config: AcousticVerificationConfig,
    ) -> Run {
        // Stage 0: a full stop written for a pause inside a sentence goes, and
        // letters said one by one become an abbreviation, which the dictionary
        // can then read. A paragraph mark (U+2029, set where a long pause
        // followed a sentence) is a blank line where prose is going and a plain
        // space everywhere else.
        let literal = self.tone_profile == Some(ToneProfile::Literal)
            || crate::literal::whole_draft(recognized);
        let joined = if literal {
            recognized.to_string()
        } else {
            spelled::join(&false_stops::join(recognized, self.mode))
        };
        // A paragraph still separates "to" and "day" here, even in verbatim mode.
        let joined = if literal {
            joined
        } else {
            split_time::join(&joined, &self.saved_split_days())
        };
        let marked = joined.replace(
            PARAGRAPH_MARK,
            if !literal && self.mode == clean::PromptMode::Prose {
                "\n\n"
            } else {
                " "
            },
        );
        let recognized = marked.as_str();
        // A literal draft bypasses cleanup, formatting and command parsing together.
        if literal {
            let output = Output {
                text: recognized.to_string(),
                command: None,
            };
            let spans = span::detect(&output.text);
            return Run {
                provenance: Provenance {
                    after_dictionary: recognized.to_string(),
                    final_text: output.text.clone(),
                    spans,
                },
                output,
            };
        }
        let before_snippets = || {
            self.prepare_snippets(recognized, timed_words, scorer, acoustic_config)
                .1
        };
        let mut parsed = parse_trailing_command(recognized);
        // The cleanup retry may repair a sentence boundary, never a veto.
        let mut refused_only_as_mid_sentence = false;
        if parsed.command == Some(TrailingCommand::PressReturn) {
            let allowed = self.allow_press_return_command
                && !ends_in_negation(&parsed.text)
                && !self.saved_ending(recognized, &parsed.text, before_snippets);
            if !allowed || !ends_sentence(&parsed.text) {
                refused_only_as_mid_sentence = allowed;
                parsed = ParsedCommand {
                    text: recognized.to_string(),
                    command: None,
                };
            }
        }

        let mut stages = self.transform(&parsed.text, timed_words, scorer, acoustic_config);
        // A hesitation or stutter right before "Send it." hides it from the
        // parser above ("…first. Um, send it.") and is gone once the text is
        // clean, so Return is decided once more on the cleaned text, by the
        // same rules: allowed here, and "Send it." as its own final sentence.
        // Only when "Send it." was the last thing said: words after it that
        // cleanup removed ("Stop, scratch that.") were taking the send back,
        // and a dictionary entry that writes "send it" was never the command.
        // The sentence end has to be said as well, so it is checked again on
        // what was said, cleaned the same way but without the dictionary: a
        // full stop an entry writes ("Acme Inc.") is not one.
        if refused_only_as_mid_sentence && parsed.command.is_none() {
            let words = clean::clean(
                recognized,
                self.spoken_corrections,
                &HashSet::new(),
                self.mode,
            );
            let said = parse_trailing_command(&words);
            let cleaned = parse_trailing_command(&stages.1);
            if said.command == Some(TrailingCommand::PressReturn)
                && ends_sentence(&said.text)
                && !ends_in_negation(&said.text)
                && !self.saved_ending(&words, &said.text, before_snippets)
                && cleaned.command == Some(TrailingCommand::PressReturn)
                && ends_sentence(&cleaned.text)
            {
                stages.1 = cleaned.text.trim().to_string();
                parsed = cleaned;
            }
        }
        // A command with nothing left to act on is just words, as when it is
        // spoken alone — never an empty insert that reads as "nothing was
        // recognized" with the command silently gone. Before a Return, nothing
        // but hesitation is nothing too: "Um. Send it." never sends "Um.".
        // Cleanup or a saved phrase can also expose a final “don't” or “не”.
        if let Some(command) = parsed.command {
            if stages.1.is_empty()
                || clean::is_only_hesitation(&stages.1)
                || (command == TrailingCommand::PressReturn && ends_in_negation(&stages.1))
            {
                parsed = ParsedCommand {
                    text: recognized.to_string(),
                    command: None,
                };
                stages = self.transform(recognized, timed_words, scorer, acoustic_config);
            }
        }
        let (after_dictionary, polished) = stages;

        // Stage 9: materializing the newline — strictly last, or the polisher's
        // trim would cut it off again.
        let output = if parsed.command == Some(TrailingCommand::NewLine) && !polished.is_empty() {
            // "New line" is a command that cannot be carried out by a keypress:
            // Return would send the message. So the break goes straight into the
            // text and is inserted along with it. The words used to be cut out of
            // the text with nothing happening in return — the whole command
            // vanished.
            Output {
                text: format!("{polished}\n"),
                command: None,
            }
        } else {
            Output {
                text: polished,
                command: parsed.command,
            }
        };

        let spans = span::detect(&output.text);
        Run {
            provenance: Provenance {
                after_dictionary,
                final_text: output.text.clone(),
                spans,
            },
            output,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(spoken: &str, written: &str) -> DictionaryReplacement {
        DictionaryReplacement::new("id", spoken, written)
    }

    fn plain() -> TextPipeline {
        TextPipeline::default()
    }

    #[test]
    fn a_trailing_command_is_split_off_the_text() {
        let parsed = parse_trailing_command("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}");
        assert_eq!(parsed.command, Some(TrailingCommand::PressReturn));
        assert_eq!(
            parsed.text,
            "\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}"
        );
    }

    #[test]
    fn closing_punctuation_does_not_hide_the_command() {
        let parsed = parse_trailing_command("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}.");
        assert_eq!(parsed.command, Some(TrailingCommand::PressReturn));
    }

    #[test]
    fn cleanup_cannot_hide_a_negation_before_return() {
        let mut path = TextPipeline {
            snippets: vec![VoiceSnippet {
                id: "id".into(),
                trigger: "veto".into(),
                expansion: "Do not".into(),
            }],
            allow_press_return_command: true,
            ..Default::default()
        };
        for (said, ending) in [
            ("Draft. Don’t, um. Send it.", "Send it"),
            ("План. Не, эм. Отправь.", "Отправь"),
            ("Draft. Veto. Press enter.", "Press enter"),
            ("Draft. Veto. Um, send it.", "send it"),
        ] {
            let result = path.process(said);
            assert_eq!(result.command, None, "{said}");
            assert!(
                result.text.to_lowercase().contains(&ending.to_lowercase()),
                "{said}"
            );
            path.allow_press_return_command = false;
            assert_eq!(result.text, path.process(said).text, "{said}");
            path.allow_press_return_command = true;
        }
        for said in [
            "Ready? Send it.",
            "Draft. Um, send it.",
            "Не забудь. Отправь.",
        ] {
            assert_eq!(
                path.process(said).command,
                Some(TrailingCommand::PressReturn),
                "{said}"
            );
        }
    }

    #[test]
    fn an_isolated_negation_before_return_stays_in_the_draft() {
        let mut path = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        for said in [
            "Draft. Don't. Send it.",
            "Please don’t. Press enter.",
            "Do not. Um, send it.",
            "План. Не. Отправь.",
            "Не. Отправить.",
            "Никогда не. Энтер.",
        ] {
            let result = path.process(said);
            assert_eq!(result.command, None, "{said}");
            path.allow_press_return_command = false;
            assert_eq!(result.text, path.process(said).text, "{said}");
            path.allow_press_return_command = true;
        }
        for said in [
            "I don't agree. Send it.",
            "Ready? Send it.",
            "Не забудь. Отправь.",
        ] {
            assert_eq!(
                path.process(said).command,
                Some(TrailingCommand::PressReturn),
                "{said}"
            );
        }
    }

    #[test]
    fn saved_text_can_claim_return_words_but_cannot_authorize_return() {
        let snippet = |trigger: &str, expansion: &str| VoiceSnippet {
            id: "id".into(),
            trigger: trigger.into(),
            expansion: expansion.into(),
        };
        let mut path = TextPipeline {
            replacements: vec![entry("энтер", "переход")],
            snippets: vec![
                snippet("Send it", "Leave unsent"),
                snippet("отправь", "Оставь здесь"),
                snippet("enter", "a key"),
                snippet("Отправить", "План. Энтер."),
            ],
            allow_press_return_command: true,
            ..Default::default()
        };
        for (said, kept) in [
            ("Draft. Send it.", "Leave unsent"),
            ("Draft. Um, send it.", "Leave unsent"),
            ("План. Отправь!", "Оставь здесь"),
            ("Draft. Press enter.", "a key"),
            ("План. Энтер.", "переход"),
            ("План. Отправить.", "План. Энтер."),
            ("План. Эм, отправить.", "План. Энтер."),
        ] {
            let result = path.process(said);
            assert_eq!(result.command, None, "{said}");
            assert!(
                result.text.to_lowercase().contains(&kept.to_lowercase()),
                "{said}"
            );
            path.allow_press_return_command = false;
            assert_eq!(result.text, path.process(said).text, "{said}");
            path.allow_press_return_command = true;
        }
        path.snippets = vec![snippet("send it later", "wait")];
        assert_eq!(
            path.process("Ready? Send it.").command,
            Some(TrailingCommand::PressReturn)
        );
    }

    #[test]
    fn dictionary_yo_match_keeps_return_in_the_draft() {
        let mut path = TextPipeline::with_replacements(vec![
            entry("Семён. Отправь", "Оставь в черновиках"),
            entry("энтёр", "переход"),
        ]);
        for (said, kept) in [
            ("Семен. Отправь.", "Оставь в черновиках"),
            ("План. Энтер.", "переход"),
        ] {
            // Prove the real exact dictionary owns these words even without ё.
            assert!(
                dictionary::apply_exact(&path.replacements, said).contains(kept),
                "{said}"
            );
            path.allow_press_return_command = false;
            let draft = path.process(said).text;
            assert!(
                draft.to_lowercase().contains(&kept.to_lowercase()),
                "{said}"
            );
            path.allow_press_return_command = true;
            let result = path.process(said);
            assert_eq!(result.command, None, "{said}");
            assert_eq!(result.text, draft, "{said}");
        }
        assert_eq!(
            path.process("План. Отправь.").command,
            Some(TrailingCommand::PressReturn)
        );
    }

    #[test]
    fn question_belongs_to_the_last_phrase_only() {
        for tail in [
            "Send it",
            "Press enter",
            "Отправь",
            "Отправить",
            "Энтер",
            "Enter",
        ] {
            for ending in ["?", "?!", "!?", " ? !."] {
                let text = format!("План готов. {tail}{ending}");
                let parsed = parse_trailing_command(&text);
                assert_eq!(parsed.command, None, "{text}");
                assert_eq!(parsed.text, text);
            }
            let command = parse_trailing_command(&format!("План готов? {tail}!"));
            assert_eq!(
                command.command,
                Some(TrailingCommand::PressReturn),
                "{tail}"
            );
            assert_eq!(command.text, "План готов?");
        }
        assert_eq!(
            parse_trailing_command("Draft. New line?").command,
            Some(TrailingCommand::NewLine)
        );
    }

    #[test]
    fn the_command_word_in_the_middle_is_an_ordinary_word() {
        let parsed = parse_trailing_command("\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C} \u{044D}\u{0442}\u{043E} \u{0437}\u{0430}\u{0432}\u{0442}\u{0440}\u{0430}");
        assert_eq!(parsed.command, None);
    }

    #[test]
    fn a_command_must_be_a_whole_word_not_the_tail_of_one() {
        let parsed = parse_trailing_command("\u{043F}\u{0435}\u{0440}\u{0435}\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}");
        assert_eq!(parsed.command, None);
    }

    /// A command spoken alone leaves nothing to insert, and Return in somebody
    /// else's window cannot be guessed at.
    #[test]
    fn a_command_spoken_alone_stays_a_word() {
        let parsed =
            parse_trailing_command("\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}");
        assert_eq!(parsed.command, None);
        assert_eq!(
            parsed.text,
            "\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}"
        );
    }

    #[test]
    fn press_return_is_off_unless_explicitly_allowed() {
        let output = plain().process("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}");
        assert_eq!(output.command, None);
        // And the word stays in the text rather than being silently eaten.
        assert!(output
            .text
            .to_lowercase()
            .contains("\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}"));

        let allowing = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        assert_eq!(
            allowing.process("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}. \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}").command,
            Some(TrailingCommand::PressReturn)
        );
        // Mid-thought it stays words: Return submits irreversibly.
        assert_eq!(allowing.process("and then we send it").command, None);
        assert_eq!(allowing.process("Review the doc, send it.").command, None);
    }

    /// The recognizer writes a spoken "энтер" in Latin letters more often than
    /// not. After Russian words it presses Return all the same.
    #[test]
    fn enter_in_latin_letters_is_a_command_after_russian_words() {
        let terminal = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        for said in ["Проверь тесты. Энтер.", "Проверь тесты. Enter."]
        {
            let output = terminal.process(said);
            assert_eq!(output.command, Some(TrailingCommand::PressReturn), "{said}");
            assert_eq!(output.text, "Проверь тесты.", "{said}");
        }
        for words in [
            "Проверь тесты и нажми Enter.",
            "The key is this one. Enter.",
            "Enter.",
        ] {
            let output = terminal.process(words);
            assert_eq!(output.command, None, "{words}");
            assert_eq!(output.text, words);
        }
        assert_eq!(plain().process("Проверь тесты. Enter.").command, None);
    }

    #[test]
    fn lowercase_enter_keeps_its_stop() {
        let terminal = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        let output = terminal.process("Проверь тесты. enter.");
        assert_eq!(output.command, Some(TrailingCommand::PressReturn));
        assert_eq!(output.text, "Проверь тесты.");
        assert_eq!(
            terminal.process("The key is this one. enter.").command,
            None
        );
        assert_eq!(
            terminal.process("Нажми. enter в окне.").text,
            "Нажми enter в окне."
        );
    }

    #[test]
    fn a_cue_right_after_a_cue_and_a_pause() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            prose.process("Новый пункт.\u{2029}Новый пункт хлеб.").text,
            "-\n- Хлеб."
        );
        assert_eq!(
            prose.process("New bullet.\u{2029}New bullet bread.").text,
            "-\n- Bread."
        );
    }

    #[test]
    fn lowercase_bullets_keep_their_stop() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        for cue in ["bullet", "булет"] {
            assert_eq!(
                prose
                    .process(&format!("Вот список. {cue} купить молоко."))
                    .text,
                "Вот список.\n- Купить молоко."
            );
        }
        assert_eq!(
            prose.process("Take the. bullet train.").text,
            "Take the bullet train."
        );
    }

    #[test]
    fn bullet_keeps_the_spelling_of_its_first_identifier() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            prose.process("Вот список. bullet eSIM для поездки.").text,
            "Вот список.\n- eSIM для поездки."
        );
    }

    #[test]
    fn repeated_list_entries_on_separate_lines_are_not_restarts() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            prose
                .process("bullet point ship\nbullet point ship\nend.")
                .text,
            "- Ship\n- Ship\nend."
        );
        let cues = "bullet point\r\n".repeat(12);
        assert_eq!(
            prose.process(&format!("{cues}end.")).text,
            format!("{}- End.", "-\n".repeat(11))
        );
    }

    #[test]
    fn latin_bullet_before_a_quantity_or_product_in_russian() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            prose
                .process("Вот список. Bullet 5 яиц. Bullet молоко.")
                .text,
            "Вот список.\n- 5 яиц.\n- Молоко."
        );
        assert_eq!(
            prose.process("Вот задачи. bullet GitHub ревью.").text,
            "Вот задачи.\n- GitHub ревью."
        );
        assert_eq!(
            prose.process("Bullet 5 is wrong.").text,
            "Bullet 5 is wrong."
        );
    }

    /// "Bullet" before a quantity, a time or a loanword is unclear. A heading
    /// and a second bullet make it a list.
    #[test]
    fn an_unclear_bullet_is_an_item_only_in_a_list() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        for (heard, list) in [
            (
                "Вот задачи. Bullet meeting в среду. Bullet купить молоко.",
                "Вот задачи.\n- Meeting в среду.\n- Купить молоко.",
            ),
            (
                "Вот задачи. Bullet email Ане. Bullet deploy в пятницу.",
                "Вот задачи.\n- Email Ане.\n- Deploy в пятницу.",
            ),
            (
                "Рецепт. Bullet 0,5 литра молока. Bullet 5-6 яиц. Bullet соль.",
                "Рецепт.\n- 0,5 литра молока.\n- 5-6 яиц.\n- Соль.",
            ),
            (
                "План на день. Bullet 15:30 созвон. Bullet 17:00 спортзал.",
                "План на день.\n- 15:30 созвон.\n- 17:00 спортзал.",
            ),
            (
                "Вот задачи. bullet meeting в среду. bullet купить молоко.",
                "Вот задачи.\n- Meeting в среду.\n- Купить молоко.",
            ),
        ] {
            assert_eq!(prose.process(heard).text, list);
        }
        for text in [
            // One bullet is a name, with a heading or without one.
            "Bullet meeting у нас каждый понедельник.",
            "Вот план. Bullet 5-6 мм нужен для охоты.",
            // Two are too, when no heading comes before them.
            "Bullet email не доходит. Bullet deploy упал.",
            "Наш план сорвался. Bullet email не доходит. Bullet deploy упал.",
            // A version and a chess clock are no quantity and no time.
            "Вот план. Bullet 2.0 выходит в среду. Bullet 2.1 выходит в мае.",
            "Вот план. Bullet 1:0 играем в среду. Bullet 2:1 играем в мае.",
            "Вот список. Bullet Journal для планов. Bullet Train для поездки.",
        ] {
            assert_eq!(prose.process(text).text, text);
        }
        assert_eq!(
            prose.process("Вот план. bullet meeting в среду.").text,
            "Вот план bullet meeting в среду."
        );
    }

    #[test]
    fn a_list_begins_at_its_own_heading_and_ends_with_its_items() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        for text in [
            // No hour has 65 minutes, no day 24 hours: these are scores.
            "Вот список. Bullet 78:65 обыграл Химки. Bullet 24:10 обыграл ЦСКА.",
            // It says where the paper is, not what the list is for.
            "Рецепт на столе. Bullet 0,5 мг мне не помог. Bullet 1,5 мг тоже не помог.",
        ] {
            assert_eq!(prose.process(text).text, text);
        }
        for (heard, written) in [
            // The list is over, and then "Bullet" is a name again.
            (
                "Вот задачи. Bullet купить чай. Bullet 5-6 яиц. Теперь о приложении. Bullet 1,5 года стоит на месте.",
                "Вот задачи.\n- Купить чай.\n- 5-6 яиц. Теперь о приложении. Bullet 1,5 года стоит на месте.",
            ),
            (
                "Буллет взять ключи. Вот задачи. Bullet meeting в среду. Bullet email Ане.",
                "- Взять ключи. Вот задачи.\n- Meeting в среду.\n- Email Ане.",
            ),
            (
                "Заметки\r\nВот план. Bullet meeting в среду. Bullet email Ане.",
                "Заметки\r\nВот план.\n- Meeting в среду.\n- Email Ане.",
            ),
            // Code is no second item, so the pause goes as before.
            (
                "Вот план. bullet meeting в среду `а. Bullet хлеб.`",
                "Вот план bullet meeting в среду `а. Bullet хлеб.`",
            ),
        ] {
            assert_eq!(prose.process(heard).text, written);
        }
        assert_eq!(
            plain()
                .process("Вот план. bullet meeting в среду. bullet email в пятницу.")
                .text,
            "Вот план bullet meeting в среду bullet email в пятницу."
        );
    }

    #[test]
    fn an_errand_makes_a_list_without_a_heading() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        for (heard, list) in [
            (
                "Bullet meeting в среду, bullet call Anna.",
                "- Meeting в среду\n- Call Anna.",
            ),
            (
                "Bullet meeting в среду, bullet email Kate, bullet call Anna",
                "- Meeting в среду\n- Email Kate\n- Call Anna",
            ),
            (
                "Пункт первый купить хлеб, пункт второй позвонить Ане.",
                "- Купить хлеб\n- Позвонить Ане.",
            ),
            (
                "Пункт первый. Купить хлеб. Пункт второй. Буллет или маркер.",
                "- Купить хлеб.\n- Буллет или маркер.",
            ),
        ] {
            assert_eq!(prose.process(heard).text, list);
        }
        for text in [
            "Bullet meeting у нас по средам, bullet review по пятницам.",
            "Bullet review мне понравился, bullet call Zoom отменил.",
            "Bullet call Anna.",
            // Clauses of a contract, and the lawyer's words for changing them.
            "Пункт первый исключить, пункт второй изложить в новой редакции.",
            "Пункт первый разрешает звонить, пункт второй встретиться с адвокатом.",
            "Вот план. Пункт первый мы обсудили. Пункт второй отложили.",
            "Пункт первый купить хлеб.",
            "Пункт второй купить хлеб, пункт первый позвонить Ане.",
        ] {
            assert_eq!(prose.process(text).text, text);
        }
    }

    /// In a terminal a hesitation or stutter right before "Send it." is gone
    /// once the text is clean, and what is left is "Send it." as its own final
    /// sentence: Return, not the words typed at the prompt.
    #[test]
    fn a_hesitation_or_stutter_before_send_it_still_presses_return() {
        let terminal = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        for said in [
            "git status. Um, send it.",
            "git status. Uh, send it.",
            "git status. Send, send it.",
        ] {
            let output = terminal.process(said);
            assert_eq!(output.text, "Git status.", "{said}");
            assert_eq!(output.command, Some(TrailingCommand::PressReturn), "{said}");
        }
        // Every other rule still holds: never mid-sentence, never alone,
        // never outside a terminal.
        for said in [
            "Review the doc, um, send it.",
            "and then we, uh, send it",
            "Uh, send it.",
        ] {
            assert_eq!(terminal.process(said).command, None, "{said}");
        }
        let elsewhere = plain().process("git status. Um, send it.");
        assert_eq!(elsewhere.command, None);
        assert_eq!(elsewhere.text, "Git status. Send it.");
    }

    /// Cleanup keeps a hesitation that is also a word ("Um.", "Э.") when it
    /// stands alone, so it can be all that is left before "Send it.". Nothing
    /// but hesitation is nothing to send: the take is typed as words and
    /// Return is not pressed. One real word is enough.
    #[test]
    fn nothing_but_a_hesitation_is_never_typed_and_sent() {
        let terminal = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        for said in [
            "Um. Um, send it.",
            "Um. Uh, send it.",
            "Um.\u{2029}Uh, send it.",
            "Um. Send it.",
            "Hmm, um. Send it.",
            "Er. Send it.",
            "Mmm. Send it.",
            "\u{042D}. \u{042D}, \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}.",
            "\u{042D}\u{043C}. \u{042D}, \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}.",
        ] {
            assert_eq!(terminal.process(said).command, None, "{said}");
        }
        assert_eq!(terminal.process("Um. Um, send it.").text, "Um. Send it.");
        for said in [
            "Yes. Um, send it.",
            "\u{0414}\u{0430}. \u{042D}, \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}.",
        ] {
            assert_eq!(
                terminal.process(said).command,
                Some(TrailingCommand::PressReturn),
                "{said}"
            );
        }
    }

    /// Return is decided on the cleaned text only when "Send it." was the last
    /// thing said. Words after it that cleanup takes away ("Stop, scratch
    /// that.") mean the person was taking the send back, and a dictionary
    /// entry that writes "send it" was never the command said aloud.
    #[test]
    fn send_it_is_return_only_when_it_was_the_last_thing_said() {
        let terminal = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        for said in [
            "Fix the failing test. Send it. Stop, scratch that.",
            "git push --force. Send it. Hold on, scratch that.",
            "git push --force. Send it. Not yet. Scratch that.",
            "rm -rf build. Send it. Uh, hold on, scratch that.",
        ] {
            assert_eq!(terminal.process(said).command, None, "{said}");
        }
        let ship_it = TextPipeline {
            replacements: vec![entry("ship it", "send it")],
            allow_press_return_command: true,
            ..Default::default()
        };
        for said in ["git status. Ship it.", "git status. Um, ship it."] {
            assert_eq!(ship_it.process(said).command, None, "{said}");
        }
    }

    /// The sentence end before "Send it." has to be one the person said. A
    /// dictionary entry that writes one ("Acme Inc.", ".") is not a sentence
    /// ending in what was said, so "tell acme send it" stays words.
    #[test]
    fn a_sentence_end_the_dictionary_wrote_does_not_press_return() {
        let acme = TextPipeline {
            replacements: vec![entry("acme", "Acme Inc.")],
            allow_press_return_command: true,
            ..Default::default()
        };
        for said in ["tell acme send it", "ask acme, um, send it"] {
            assert_eq!(acme.process(said).command, None, "{said}");
        }
        let dot = TextPipeline {
            replacements: vec![entry("dot", ".")],
            allow_press_return_command: true,
            ..Default::default()
        };
        assert_eq!(dot.process("git add dot send it").command, None);
        assert_eq!(
            acme.process("tell acme. Um, send it.").command,
            Some(TrailingCommand::PressReturn),
            "a sentence end that was said"
        );
    }

    /// A line break goes into the text, because pressing Return would send the
    /// message instead of breaking the line.
    #[test]
    fn new_line_becomes_a_character_not_a_keypress() {
        let output = plain().process("\u{043F}\u{0435}\u{0440}\u{0432}\u{0430}\u{044F} \u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}");
        assert_eq!(output.command, None);
        assert!(output.text.ends_with('\n'), "got {:?}", output.text);
        assert!(!output.text.to_lowercase().contains("\u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}"));
    }

    /// A person who pauses before saying "New line." still gets a line break,
    /// not the words under a blank line.
    #[test]
    fn new_line_said_after_a_long_pause_is_still_a_line_break() {
        let prose = TextPipeline {
            mode: clean::PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            prose.process("Dear John.\u{2029}New line.").text,
            "Dear John.\n"
        );
        assert_eq!(
            prose.process("\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}.\u{2029}\u{041D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}.").text,
            "\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}.\n"
        );
        assert_eq!(
            plain().process("Dear John.\u{2029}New line.").text,
            "Dear John.\n"
        );
    }

    /// Stage 9 runs after the polisher on purpose: the polisher trims trailing
    /// whitespace and would take the newline with it.
    #[test]
    fn the_newline_survives_the_polisher() {
        let output = plain().process("  \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}  \u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}  ");
        assert_eq!(output.text, "\u{0422}\u{0435}\u{043A}\u{0441}\u{0442}\n");
    }

    /// The rule the whole protection model rests on: a person's stated will
    /// outranks span protection, and the stage order is what says so.
    #[test]
    fn an_exact_replacement_reaches_inside_what_would_become_a_span() {
        let pipeline = TextPipeline::with_replacements(vec![entry("Foo", "Bar")]);
        let output = pipeline.process("Foo.Output");
        assert_eq!(output.text, "Bar.Output");
    }

    #[test]
    fn a_phonetic_guess_does_not_reach_inside_a_span() {
        let pipeline = TextPipeline::with_replacements(vec![entry(
            "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}",
            "deploy",
        )]);
        let output = pipeline.process("`\u{0434}\u{0438}\u{043F}\u{043B}\u{043E}\u{0439}`");
        assert_eq!(
            output.text,
            "`\u{0434}\u{0438}\u{043F}\u{043B}\u{043E}\u{0439}`"
        );
    }

    #[test]
    fn turning_phonetic_matching_off_leaves_the_exact_pass_alone() {
        let replacements = vec![entry(
            "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}",
            "deploy",
        )];
        let exact_only = TextPipeline {
            replacements: replacements.clone(),
            phonetic_matching: false,
            ..Default::default()
        };
        assert_eq!(
            exact_only
                .process("\u{0434}\u{0438}\u{043F}\u{043B}\u{043E}\u{0439}")
                .text,
            "\u{0414}\u{0438}\u{043F}\u{043B}\u{043E}\u{0439}"
        );
        assert_eq!(
            exact_only
                .process("\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}")
                .text,
            "Deploy"
        );
    }

    #[test]
    fn the_whole_chain_runs_in_order() {
        let pipeline = TextPipeline::with_replacements(vec![entry(
            "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}",
            "Sentry",
        )]);
        let output = pipeline.process("  \u{043E}\u{0448}\u{0438}\u{0431}\u{043A}\u{0430} \u{0432} \u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438} ,  \u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} TextPipeline.Output  ");
        assert_eq!(output.text, "\u{041E}\u{0448}\u{0438}\u{0431}\u{043A}\u{0430} \u{0432} Sentry, \u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} TextPipeline.Output");
    }

    #[test]
    fn provenance_records_every_stage_boundary() {
        let pipeline = TextPipeline::with_replacements(vec![entry(
            "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}",
            "Sentry",
        )]);
        let run = pipeline.run("  \u{043E}\u{0448}\u{0438}\u{0431}\u{043A}\u{0430} \u{0432} \u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}  ");
        assert_eq!(
            run.provenance.after_dictionary,
            "\u{043E}\u{0448}\u{0438}\u{0431}\u{043A}\u{0430} \u{0432} Sentry"
        );
        assert_eq!(run.provenance.final_text, run.output.text);
    }

    /// The privacy guarantee: nothing that was dictated can leave through a log
    /// line, however carelessly it interpolates.
    #[test]
    fn the_provenance_description_carries_no_dictated_text() {
        let run = plain().run("\u{0441}\u{043E}\u{0432}\u{0435}\u{0440}\u{0448}\u{0435}\u{043D}\u{043D}\u{043E} \u{0441}\u{0435}\u{043A}\u{0440}\u{0435}\u{0442}\u{043D}\u{044B}\u{0439} \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}");
        let rendered = run.provenance.to_string();
        for word in [
            "\u{0441}\u{043E}\u{0432}\u{0435}\u{0440}\u{0448}\u{0435}\u{043D}\u{043D}\u{043E}",
            "\u{0441}\u{0435}\u{043A}\u{0440}\u{0435}\u{0442}\u{043D}\u{044B}\u{0439}",
            "\u{0442}\u{0435}\u{043A}\u{0441}\u{0442}",
        ] {
            assert!(!rendered.contains(word), "leaked {word} in {rendered}");
        }
    }

    #[test]
    fn empty_and_blank_input_produce_nothing() {
        assert_eq!(plain().process("").text, "");
        assert_eq!(plain().process("    ").text, "");
    }

    #[test]
    fn processing_is_idempotent_over_its_own_output() {
        let pipeline = TextPipeline::with_replacements(vec![entry(
            "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}",
            "Sentry",
        )]);
        for text in [
            "\u{043E}\u{0448}\u{0438}\u{0431}\u{043A}\u{0430} \u{0432} \u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}",
            "\u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} TextPipeline.Output \u{0438} `git log`",
            "\u{043F}\u{0443}\u{0442}\u{044C} /usr/local/bin \u{0442}\u{0443}\u{0442}",
        ] {
            let once = pipeline.process(text).text;
            assert_eq!(pipeline.process(&once).text, once, "{text}");
        }
    }
}
