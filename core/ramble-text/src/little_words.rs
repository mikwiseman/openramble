//! Tier A: words of one or two letters and the ~150 most frequent function
//! words of English and Russian. A single-word rule for one of these is never
//! applied blindly and never learned alone from one edit.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/LittleWords.swift`.

use std::ops::Range;

/// Whether `spoken` is a single Tier A word.
pub fn is_little(spoken: &str) -> bool {
    let trimmed = spoken.trim();
    if trimmed.is_empty() || trimmed.chars().any(char::is_whitespace) {
        return false;
    }
    (trimmed.chars().all(char::is_alphabetic) && trimmed.chars().count() <= 2) || is_listed(trimmed)
}

pub(crate) fn is_listed(word: &str) -> bool {
    let key = fold(word);
    ENGLISH.binary_search(&key.as_str()).is_ok() || RUSSIAN.binary_search(&key.as_str()).is_ok()
}

/// A learned rule can include unchanged neighbours. Check the word it changes,
/// wherever that word occurs in the phrase.
pub(crate) fn guarded_positions(spoken: &str, written: &str) -> Vec<usize> {
    if is_little(spoken) {
        return vec![0];
    }
    if !spoken.chars().any(char::is_whitespace) {
        return Vec::new();
    }
    let before: Vec<&str> = spoken.split_whitespace().collect();
    let after: Vec<&str> = written.split_whitespace().collect();
    if before.len() == after.len() {
        // A whole name such as "The The" or "Hmm Labs" has no unchanged
        // neighbour. An acronym can still change "I" even in "The AI".
        let has_context = before.iter().zip(after.iter()).any(|(b, a)| b == a);
        return (0..before.len())
            .filter(|&i| {
                before[i] != after[i]
                    && (has_context || after[i].chars().skip(1).any(char::is_uppercase))
                    && is_little(before[i])
            })
            .collect();
    }
    // One little word may expand into several. A whole phrase that contracts
    // to a name ("open a" → "OpenAI") has no such slot.
    if after.len() <= before.len() {
        return Vec::new();
    }
    let index = before
        .iter()
        .zip(after.iter())
        .take_while(|(b, a)| b == a)
        .count();
    if index >= before.len() || !is_little(before[index]) {
        return Vec::new();
    }
    let rest = &before[index + 1..];
    if after[after.len() - rest.len()..] == *rest {
        vec![index]
    } else {
        Vec::new()
    }
}

/// Whether a match of a Tier A single-word rule over `text[start..end]` stands
/// in a grammatical slot that excludes its ordinary reading. In doubt, `false`.
pub(crate) fn allows_match(
    spoken: &str,
    written: &str,
    text: &[char],
    start: usize,
    end: usize,
) -> bool {
    if touches_joining(text, start, end, false) {
        return false;
    }
    let key = fold(spoken.trim());
    let prev_span = neighbor_span(true, start, end, text);
    let next_span = neighbor_span(false, start, end, text);
    let prev = prev_span.map(|(s, e)| fold_slice(&text[s..e]));
    let next = next_span.map(|(s, e)| fold_slice(&text[s..e]));
    let next2 = next_span
        .and_then(|(s, e)| neighbor_span(false, s, e, text))
        .map(|(s, e)| fold_slice(&text[s..e]));
    // An entry that deletes a hesitation is carried out however often it was
    // said, but not beside a mark, which would stay alone. "Да ну" and "ну и
    // ну" say something.
    if written.is_empty() && HESITATIONS.contains(&key.as_str()) {
        let is_a_saying = key == "ну"
            && (matches!(prev.as_deref(), Some("да" | "и"))
                || (next.as_deref() == Some("и") && next2.as_deref() == Some("ну")));
        return (prev.is_some() || next.is_some())
            && (prev.is_some() || start == 0)
            && (next.is_some() || end == text.len())
            && !is_a_saying;
    }
    if prev.as_deref() == Some(key.as_str()) {
        return false;
    }

    let listed = is_listed(&key);
    let key_len = key.chars().count();
    if !listed && key_len == 2 {
        if written.is_empty() {
            return true;
        }
        if prev.is_none()
            && next.is_none()
            && !has_vowel(&key)
            && text.iter().filter(|c| !c.is_whitespace()).count() == end - start
        {
            return true;
        }
        if is_ascii_word(&key)
            && prev.as_deref().is_some_and(is_cyrillic_word)
            && next.as_deref().is_none_or(is_cyrillic_word)
        {
            return true;
        }
    }

    // "written by I assistants": nobody says "I" of an assistant, only "am I
    // assistant".
    if key == "i"
        && matches!(next.as_deref(), Some("assistant" | "assistants"))
        && !matches!(prev.as_deref(), Some("am" | "was"))
    {
        return true;
    }
    if let Some(prev) = prev.as_deref() {
        if ENGLISH_DETERMINERS.contains(&prev)
            && ((!listed && key_len == 2) || ENGLISH_TARGETS.contains(&key.as_str()))
        {
            if key == "i" {
                if let Some(next) = next.as_deref() {
                    if next == "in"
                        || ENGLISH_FIRST_PERSON_VERBS.contains(&next)
                        || ENGLISH_SYMBOL_NOUNS.contains(&next)
                    {
                        return false;
                    }
                    if prev == "the" && ENGLISH_LOCATIVE_PREPOSITIONS.contains(&next) {
                        return false;
                    }
                    if prev == "the"
                        && next == "and"
                        && next2.as_deref().is_some_and(is_english_letter_or_roman)
                    {
                        return false;
                    }
                    // "remove the I from IT", "the I of API": the letter,
                    // beside the word that holds it. "The AI from IBM" is not
                    // taken out of anything.
                    let taken_out = next == "from"
                        && prev_span
                            .and_then(|(s, e)| neighbor_span(true, s, e, text))
                            .is_some_and(|(s, e)| {
                                ENGLISH_REMOVALS.contains(&fold_slice(&text[s..e]).as_str())
                            });
                    let whole = next_span
                        .and_then(|(s, e)| neighbor_span(false, s, e, text))
                        .map_or(&[][..], |(s, e)| &text[s..e]);
                    if (next == "of" || taken_out)
                        && whole.len() >= 2
                        && whole.contains(&'I')
                        && whole.iter().all(|c| c.is_uppercase())
                    {
                        return false;
                    }
                }
            }
            if key == "it" && next.as_deref().is_some_and(english_starts_it_clause) {
                return false;
            }
            if key == "us"
                && next
                    .as_deref()
                    .is_some_and(|w| english_starts_us_phrase(w, next2.as_deref()))
            {
                return false;
            }
            if key == "or" && next.as_deref().is_some_and(english_names_or_keyword) {
                return false;
            }
            return true;
        }
    }

    if ENGLISH_CROSS_SCRIPT.contains(&key.as_str())
        && prev.as_deref().is_some_and(is_cyrillic_word)
        && next.as_deref().is_some_and(is_cyrillic_word)
    {
        if key == "i" && prev.as_deref().is_some_and(is_russian_numbered_noun) {
            return false;
        }
        return true;
    }

    if key == "по" {
        if let Some(prev) = prev.as_deref() {
            if RUSSIAN_OBLIQUE.contains(&prev) || RUSSIAN_NEUTER.contains(&prev) {
                return next.as_deref().is_none_or(|w| !russian_po_governs(w));
            }
        }
    }

    if RUSSIAN_PREPOSITIONS.contains(&key.as_str()) {
        if let Some(prev) = prev.as_deref() {
            return RUSSIAN_OBLIQUE.contains(&prev)
                || (next.is_none() && RUSSIAN_NEUTER.contains(&prev));
        }
    }

    false
}

/// Convenience wrapper for byte ranges inside a `&str`.
pub(crate) fn allows_match_str(
    spoken: &str,
    written: &str,
    text: &str,
    range: Range<usize>,
) -> bool {
    let chars: Vec<char> = text.chars().collect();
    let start = text[..range.start].chars().count();
    let end = start + text[range].chars().count();
    allows_match(spoken, written, &chars, start, end)
}

pub(crate) fn touches_joining(text: &[char], start: usize, end: usize, deleting: bool) -> bool {
    if start > 0 {
        let mut left = start - 1;
        if matches!(text[left], '\'' | '\u{2019}' | '-' | '/') {
            return true;
        }
        if text[left] == '.' {
            // Only a deleting entry may cross a pause at a word boundary.
            if !deleting {
                return true;
            }
            while left > 0 && text[left - 1] == '.' {
                left -= 1;
            }
            if left == start - 1 || (left > 0 && !text[left - 1].is_whitespace()) {
                return true;
            }
        }
    }
    if end >= text.len() {
        return false;
    }
    match text[end] {
        '\'' | '\u{2019}' | '-' | '/' => true,
        '.' => {
            let next = text.get(end + 1);
            if next.is_some_and(|c| c.is_alphabetic() || c.is_numeric()) {
                return true;
            }
            // "my i. s. version", "all your i. and x": a letter that was
            // spelled, for a sentence does not go on in small letters.
            end - start == 1
                && text[end + 1..]
                    .iter()
                    .find(|&&c| c != ' ' && c != '\t')
                    .is_some_and(|c| c.is_lowercase())
        }
        _ => false,
    }
}

fn neighbor_span(before: bool, start: usize, end: usize, text: &[char]) -> Option<(usize, usize)> {
    let mut cursor = if before { start } else { end };
    let mut saw_space = false;
    while if before {
        cursor > 0
    } else {
        cursor < text.len()
    } {
        let step = if before { cursor - 1 } else { cursor };
        if text[step] != ' ' && text[step] != '\t' {
            break;
        }
        saw_space = true;
        cursor = if before { step } else { cursor + 1 };
    }
    if !saw_space {
        return None;
    }
    // "ё" can come as "е" and its two dots.
    let in_word = |at: usize| {
        text[at].is_alphabetic()
            || text[at].is_numeric()
            || (text[at] == '\u{0308}' && at > 0 && matches!(text[at - 1], 'е' | 'Е'))
    };
    let edge = cursor;
    while if before {
        cursor > 0
    } else {
        cursor < text.len()
    } {
        let step = if before { cursor - 1 } else { cursor };
        if !in_word(step) {
            break;
        }
        cursor = if before { step } else { cursor + 1 };
    }
    let (s, e) = if before {
        (cursor, edge)
    } else {
        (edge, cursor)
    };
    (s < e).then_some((s, e))
}

fn is_english_letter_or_roman(word: &str) -> bool {
    (word.len() == 1 && is_ascii_word(word))
        || matches!(word, "ii" | "iii" | "iv" | "vi" | "vii" | "viii" | "ix")
}

fn english_starts_it_clause(word: &str) -> bool {
    if ENGLISH_AUXILIARIES.contains(&word)
        || ENGLISH_CLAUSE_ADVERBS.contains(&word)
        || ENGLISH_IRREGULAR_PAST_VERBS.contains(&word)
    {
        return true;
    }
    let chars = word.chars().count();
    if chars >= 5 && word.ends_with("ly") && !ENGLISH_NON_CLAUSE_LY.contains(&word) {
        return true;
    }
    if chars >= 4
        && word.ends_with("ed")
        && !word.ends_with("eed")
        && word != "shed"
        && word != "sled"
    {
        return true;
    }
    if chars >= 3 && word.ends_with('s') && !is_english_plural_noun_after_it(word) {
        return true;
    }
    false
}

fn is_english_plural_noun_after_it(word: &str) -> bool {
    if ENGLISH_IT_PLURAL_NOUNS.contains(&word) {
        return true;
    }
    ENGLISH_PLURAL_NOUN_SUFFIXES
        .iter()
        .any(|suffix| word.ends_with(suffix))
}

fn english_starts_us_phrase(next: &str, next2: Option<&str>) -> bool {
    if ENGLISH_US_FOCUS_ADVERBS.contains(&next) {
        return true;
    }
    if matches!(next, "versus" | "vs" | "against" | "or" | "and")
        && next2.is_some_and(|w| ENGLISH_US_OPPONENTS.contains(&w))
    {
        return true;
    }
    matches!(next, "versus" | "vs") && next2.is_none()
}

fn english_names_or_keyword(next: &str) -> bool {
    is_listed(next) || ENGLISH_OR_KEYWORD_NOUNS.contains(&next)
}

fn russian_po_governs(word: &str) -> bool {
    if !is_cyrillic_word(word) || word.chars().count() < 2 || RUSSIAN_PO_UNGOVERNED.contains(&word)
    {
        return false;
    }
    if word.ends_with("ое") {
        return false;
    }
    if word.ends_with("ее") {
        return matches!(
            word,
            "аллее" | "батарее" | "галерее" | "идее" | "колее" | "шее"
        );
    }
    if word.ends_with("ли") {
        return RUSSIAN_PO_LI_NOUNS.contains(&word);
    }
    RUSSIAN_PO_CASE_SUFFIXES
        .iter()
        .any(|suffix| word.ends_with(suffix))
}

/// "раздел I", "главу I": a noun whose number follows.
pub(crate) fn is_russian_numbered_noun(word: &str) -> bool {
    let has = |stems: &[&str], endings: &[&str]| {
        stems.iter().any(|stem| {
            word.strip_prefix(stem)
                .is_some_and(|rest| endings.contains(&rest))
        })
    };
    if has(RUSSIAN_NUMBERED_MASC, &["", "а", "у", "е", "ом"]) {
        return true;
    }
    if has(&["том"], &["", "а", "е", "ом"]) {
        return true;
    }
    if has(
        RUSSIAN_NUMBERED_FEM_A,
        &["а", "ы", "и", "е", "у", "ой", "ей"],
    ) {
        return true;
    }
    if has(RUSSIAN_NUMBERED_FEM_IYA, &["я", "и", "ю", "ей"]) {
        return true;
    }
    if has(RUSSIAN_NUMBERED_FEM_SOFT, &["ь", "и", "ью"]) {
        return true;
    }
    if has(&["приложени"], &["е", "я", "ю", "и", "ем"]) {
        return true;
    }
    if has(&["правил"], &["о", "а", "у", "е", "ом"]) {
        return true;
    }
    if has(&["стать"], &["я", "и", "е", "ю", "ей"]) {
        return true;
    }
    if has(&["уров"], &["ень", "ня", "ню", "не", "нем"]) {
        return true;
    }
    if has(&["рисун"], &["ок", "ка", "ку", "ке", "ком"]) {
        return true;
    }
    if has(&["столб"], &["ец", "ца", "цу", "це", "цом"]) {
        return true;
    }
    has(&["римск"], &["ая", "ой", "ую", "ий", "ого", "ое"])
}

fn fold_slice(chars: &[char]) -> String {
    let s: String = chars.iter().collect();
    fold(&s)
}

fn fold(word: &str) -> String {
    word.to_lowercase()
        .replace('\u{0451}', "\u{0435}")
        .replace("\u{0435}\u{0308}", "\u{0435}")
        .replace('\u{2019}', "'")
}

fn is_ascii_word(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_lowercase())
}

fn is_cyrillic_word(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| ('\u{0430}'..='\u{044F}').contains(&c))
}

fn has_vowel(s: &str) -> bool {
    s.chars().any(|c| "aeiouyаеиоуыэюя".contains(c))
}

const ENGLISH_DETERMINERS: &[&str] = &[
    "a", "an", "every", "its", "my", "our", "the", "their", "your",
];
const ENGLISH_TARGETS: &[&str] = &[
    "he", "him", "i", "it", "me", "or", "she", "them", "they", "us", "we", "you",
];
const ENGLISH_CROSS_SCRIPT: &[&str] = &["i", "it", "us"];
const ENGLISH_FIRST_PERSON_VERBS: &[&str] = &[
    "ain", "am", "believe", "can", "could", "couldn", "did", "didn", "do", "don", "feel", "got",
    "had", "hadn", "have", "haven", "hope", "know", "like", "love", "made", "may", "mean", "might",
    "must", "need", "said", "see", "shall", "should", "shouldn", "think", "told", "want", "was",
    "went", "will", "wish", "won", "would", "wouldn",
];
const HESITATIONS: &[&str] = &["hm", "uh", "ну", "хм", "э", "эм", "ээ"];
const ENGLISH_REMOVALS: &[&str] = &[
    "cut", "delete", "deleted", "deleting", "drop", "dropped", "dropping", "erase", "erased",
    "omit", "omitted", "remove", "removed", "removes", "removing", "strip", "stripped", "take",
    "took",
];
const ENGLISH_LOCATIVE_PREPOSITIONS: &[&str] = &[
    "above",
    "after",
    "at",
    "before",
    "behind",
    "below",
    "beneath",
    "beside",
    "between",
    "in",
    "inside",
    "near",
    "next",
    "on",
    "outside",
    "over",
    "under",
    "underneath",
];
const ENGLISH_SYMBOL_NOUNS: &[&str] = &[
    "axes",
    "axis",
    "beam",
    "beams",
    "button",
    "buttons",
    "channel",
    "channels",
    "character",
    "characters",
    "column",
    "columns",
    "coordinate",
    "coordinates",
    "current",
    "currents",
    "curve",
    "curves",
    "glyph",
    "glyphs",
    "key",
    "keys",
    "letter",
    "letters",
    "matrices",
    "matrix",
    "numeral",
    "numerals",
    "pin",
    "pins",
    "row",
    "rows",
    "serif",
    "stroke",
    "subscript",
    "superscript",
    "symbol",
    "symbols",
    "tensor",
    "value",
    "values",
    "variable",
    "variables",
    "vector",
    "vectors",
    "vowel",
    "vowels",
];
const ENGLISH_AUXILIARIES: &[&str] = &[
    "ain", "can", "could", "couldn", "did", "didn", "does", "doesn", "had", "hadn", "has", "hasn",
    "is", "isn", "may", "might", "must", "should", "shouldn", "was", "wasn", "will", "won",
    "would", "wouldn",
];
const ENGLISH_CLAUSE_ADVERBS: &[&str] = &[
    "almost", "already", "also", "always", "barely", "even", "ever", "hardly", "just", "maybe",
    "nearly", "never", "not", "often", "only", "rarely", "really", "seldom", "soon", "still",
    "too", "usually",
];
const ENGLISH_NON_CLAUSE_LY: &[&str] = &[
    "anomaly",
    "assembly",
    "daily",
    "early",
    "family",
    "friendly",
    "hourly",
    "monthly",
    "quarterly",
    "rally",
    "reply",
    "supply",
    "timely",
    "weekly",
    "yearly",
];
const ENGLISH_IRREGULAR_PAST_VERBS: &[&str] = &[
    "became",
    "began",
    "blew",
    "bought",
    "broke",
    "brought",
    "built",
    "came",
    "caught",
    "chose",
    "drew",
    "drove",
    "fell",
    "felt",
    "flew",
    "forgot",
    "found",
    "froze",
    "gave",
    "got",
    "grew",
    "heard",
    "held",
    "hid",
    "kept",
    "knew",
    "left",
    "lost",
    "made",
    "meant",
    "met",
    "paid",
    "ran",
    "rode",
    "rose",
    "said",
    "sang",
    "sank",
    "sat",
    "saw",
    "sent",
    "shook",
    "shot",
    "slept",
    "sold",
    "spent",
    "spoke",
    "stood",
    "stole",
    "struck",
    "stuck",
    "swore",
    "taught",
    "thought",
    "threw",
    "told",
    "took",
    "understood",
    "went",
    "woke",
    "won",
    "wore",
    "wrote",
];
const ENGLISH_PLURAL_NOUN_SUFFIXES: &[&str] = &[
    "ss", "us", "is", "ions", "ments", "ics", "ices", "ities", "cies", "ries", "gies", "nies",
    "isms", "ships", "nesses", "ists", "tors", "eers",
];
const ENGLISH_IT_PLURAL_NOUNS: &[&str] = &[
    "accounts",
    "admins",
    "advisors",
    "alerts",
    "apps",
    "assets",
    "audits",
    "backups",
    "bills",
    "browsers",
    "budgets",
    "bugs",
    "changes",
    "clients",
    "clusters",
    "computers",
    "containers",
    "controls",
    "costs",
    "customers",
    "days",
    "desks",
    "developers",
    "devs",
    "docs",
    "drivers",
    "fees",
    "folders",
    "folks",
    "goals",
    "groups",
    "guidelines",
    "guys",
    "headers",
    "hours",
    "incidents",
    "issues",
    "items",
    "jobs",
    "laptops",
    "leaders",
    "leads",
    "logs",
    "managers",
    "members",
    "months",
    "networks",
    "officers",
    "ops",
    "owners",
    "partners",
    "plans",
    "printers",
    "problems",
    "procedures",
    "projects",
    "providers",
    "rates",
    "reports",
    "reps",
    "requests",
    "resources",
    "risks",
    "roles",
    "rooms",
    "routers",
    "rules",
    "servers",
    "specs",
    "stages",
    "standards",
    "stats",
    "steps",
    "systems",
    "tasks",
    "teams",
    "tests",
    "tickets",
    "tiers",
    "tools",
    "updates",
    "users",
    "vendors",
    "weeks",
    "workers",
    "years",
];
const ENGLISH_US_FOCUS_ADVERBS: &[&str] = &["alone", "first", "not", "only", "together", "too"];
const ENGLISH_US_OPPONENTS: &[&str] = &[
    "all",
    "everybody",
    "everyone",
    "her",
    "him",
    "me",
    "nobody",
    "others",
    "them",
    "they",
    "world",
    "you",
];
const ENGLISH_OR_KEYWORD_NOUNS: &[&str] = &[
    "block",
    "blocks",
    "branch",
    "branches",
    "button",
    "buttons",
    "case",
    "cases",
    "check",
    "checks",
    "clause",
    "clauses",
    "condition",
    "conditions",
    "conjunction",
    "conjunctions",
    "expression",
    "expressions",
    "filter",
    "filters",
    "gate",
    "gates",
    "key",
    "keys",
    "keyword",
    "keywords",
    "logic",
    "operator",
    "operators",
    "option",
    "options",
    "part",
    "parts",
    "path",
    "paths",
    "query",
    "queries",
    "rule",
    "rules",
    "side",
    "sides",
    "sign",
    "signs",
    "statement",
    "statements",
    "symbol",
    "symbols",
    "syntax",
    "test",
    "tests",
    "token",
    "tokens",
    "word",
    "words",
];
const RUSSIAN_PREPOSITIONS: &[&str] = &[
    "без",
    "в",
    "для",
    "за",
    "из",
    "к",
    "на",
    "над",
    "от",
    "по",
    "под",
    "при",
    "про",
    "с",
    "у",
    "через",
];
const RUSSIAN_OBLIQUE: &[&str] = &[
    "вашего",
    "вашем",
    "вашему",
    "вашим",
    "локального",
    "моего",
    "моем",
    "моему",
    "моим",
    "нашего",
    "нашем",
    "нашему",
    "нашим",
    "нового",
    "новом",
    "новому",
    "новым",
    "облачного",
    "отечественного",
    "планового",
    "российского",
    "свободного",
    "своего",
    "своем",
    "своему",
];
const RUSSIAN_NEUTER: &[&str] = &[
    "ваше",
    "локальное",
    "мое",
    "наше",
    "новое",
    "облачное",
    "отечественное",
    "плановое",
    "российское",
    "свое",
];
const RUSSIAN_PO_CASE_SUFFIXES: &[&str] = &[
    "у", "ю", "е", "и", "ам", "ям", "ым", "им", "ем", "ум", "ой", "ей",
];
const RUSSIAN_PO_UNGOVERNED: &[&str] = &[
    "более",
    "больше",
    "будем",
    "буду",
    "были",
    "вместе",
    "вообще",
    "все",
    "выше",
    "где",
    "даже",
    "далее",
    "если",
    "еще",
    "же",
    "и",
    "или",
    "иначе",
    "кроме",
    "ли",
    "лучше",
    "между",
    "меньше",
    "мой",
    "не",
    "ни",
    "ниже",
    "ну",
    "позже",
    "после",
    "потому",
    "почему",
    "почти",
    "при",
    "проще",
    "раньше",
    "свой",
    "среди",
    "также",
    "там",
    "твой",
    "тоже",
    "у",
    "уже",
    "хуже",
    "чаще",
    "чем",
];
const RUSSIAN_PO_LI_NOUNS: &[&str] = &[
    "боли",
    "вертикали",
    "горизонтали",
    "детали",
    "диагонали",
    "магистрали",
    "мебели",
    "медали",
    "модели",
    "морали",
    "мысли",
    "отрасли",
    "панели",
    "параллели",
    "печали",
    "постели",
    "прибыли",
    "пыли",
    "роли",
    "соли",
    "спирали",
    "цели",
];
const RUSSIAN_NUMBERED_MASC: &[&str] = &[
    "акт",
    "блок",
    "вариант",
    "зал",
    "знак",
    "индекс",
    "канал",
    "класс",
    "номер",
    "параграф",
    "план",
    "подпункт",
    "пункт",
    "раздел",
    "ряд",
    "символ",
    "тип",
    "ток",
    "тур",
    "цикл",
    "шаг",
    "эпизод",
    "этап",
];
const RUSSIAN_NUMBERED_FEM_A: &[&str] = &[
    "балк",
    "букв",
    "глав",
    "групп",
    "зон",
    "клавиш",
    "кнопк",
    "колонк",
    "матриц",
    "строк",
    "схем",
    "таблиц",
    "фаз",
    "форм",
    "цифр",
];
const RUSSIAN_NUMBERED_FEM_IYA: &[&str] = &["верси", "категори", "лини", "секци", "сери", "стади"];
const RUSSIAN_NUMBERED_FEM_SOFT: &[&str] = &["степен", "ступен", "част"];

/// Most frequent English function words, strictly sorted in UTF-8 order.
pub(crate) const ENGLISH: &[&str] = &[
    "a", "about", "above", "across", "after", "again", "against", "all", "almost", "along",
    "already", "also", "although", "always", "am", "among", "an", "and", "another", "any", "are",
    "around", "as", "at", "be", "because", "been", "before", "behind", "being", "below", "between",
    "both", "but", "by", "can", "cannot", "could", "did", "do", "does", "doing", "done", "down",
    "during", "each", "either", "else", "enough", "even", "ever", "every", "few", "for", "from",
    "had", "has", "have", "having", "he", "her", "here", "hers", "him", "his", "how", "however",
    "i", "if", "in", "into", "is", "it", "its", "just", "less", "may", "me", "might", "more",
    "most", "much", "must", "my", "neither", "never", "no", "none", "nor", "not", "now", "of",
    "off", "often", "on", "once", "one", "only", "or", "other", "our", "out", "over", "own",
    "perhaps", "quite", "rather", "really", "same", "shall", "she", "should", "since", "so",
    "some", "still", "such", "than", "that", "the", "their", "them", "then", "there", "these",
    "they", "this", "those", "though", "through", "to", "too", "toward", "under", "unless",
    "until", "up", "us", "very", "was", "we", "were", "what", "when", "where", "whether", "which",
    "while", "who", "whom", "whose", "why", "will", "with", "within", "without", "would", "yes",
    "yet", "you", "your",
];

/// Most frequent Russian function words ("ё" folded to "е"), strictly sorted in UTF-8 order.
pub(crate) const RUSSIAN: &[&str] = &[
    "а",
    "б",
    "без",
    "более",
    "будем",
    "будет",
    "буду",
    "будут",
    "бы",
    "был",
    "была",
    "были",
    "было",
    "быть",
    "в",
    "вам",
    "вас",
    "ваш",
    "ваша",
    "ваше",
    "ведь",
    "весь",
    "во",
    "вот",
    "все",
    "всегда",
    "всего",
    "всей",
    "всем",
    "всех",
    "вся",
    "вы",
    "где",
    "да",
    "даже",
    "для",
    "до",
    "его",
    "ее",
    "ей",
    "ему",
    "если",
    "есть",
    "еще",
    "ж",
    "же",
    "за",
    "здесь",
    "и",
    "из",
    "или",
    "им",
    "их",
    "к",
    "каждый",
    "как",
    "какая",
    "какие",
    "какой",
    "кем",
    "ко",
    "когда",
    "кого",
    "кому",
    "которая",
    "которое",
    "которые",
    "который",
    "кроме",
    "кто",
    "куда",
    "ли",
    "либо",
    "лишь",
    "между",
    "меня",
    "мне",
    "мог",
    "могут",
    "может",
    "можно",
    "мои",
    "мой",
    "моя",
    "мы",
    "на",
    "над",
    "надо",
    "нам",
    "нас",
    "наш",
    "наша",
    "наше",
    "не",
    "него",
    "нее",
    "ней",
    "нельзя",
    "нему",
    "нет",
    "ни",
    "никогда",
    "ним",
    "них",
    "ничего",
    "но",
    "ну",
    "нужно",
    "о",
    "об",
    "однако",
    "около",
    "он",
    "она",
    "они",
    "оно",
    "от",
    "очень",
    "перед",
    "по",
    "под",
    "пока",
    "после",
    "потом",
    "потому",
    "почему",
    "почти",
    "поэтому",
    "при",
    "про",
    "просто",
    "пусть",
    "разве",
    "с",
    "сам",
    "сама",
    "сами",
    "свои",
    "свой",
    "своя",
    "себе",
    "себя",
    "сейчас",
    "сколько",
    "со",
    "совсем",
    "среди",
    "так",
    "также",
    "такой",
    "там",
    "те",
    "тебе",
    "тебя",
    "тем",
    "теперь",
    "тех",
    "то",
    "тогда",
    "того",
    "тоже",
    "той",
    "только",
    "том",
    "тот",
    "ту",
    "тут",
    "ты",
    "у",
    "уж",
    "уже",
    "хотя",
    "чего",
    "чем",
    "чему",
    "через",
    "что",
    "чтоб",
    "чтобы",
    "эта",
    "эти",
    "этим",
    "этих",
    "это",
    "этого",
    "этой",
    "этом",
    "этот",
    "я",
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_are_strictly_sorted_and_unique() {
        for list in [ENGLISH, RUSSIAN] {
            assert!(list.len() >= 140);
            for pair in list.windows(2) {
                assert!(
                    pair[0] < pair[1],
                    "out of order: {} >= {}",
                    pair[0],
                    pair[1]
                );
            }
        }
    }

    #[test]
    fn tier_a_vs_tier_b_classification() {
        for w in [
            "I", "a", "the", "to", "and", "и", "я", "не", "это", "как", "ещё", "PR",
        ] {
            assert!(is_little(w), "expected Tier A: {w}");
        }
        for w in [
            "код",
            "цена",
            "cat",
            "cloud",
            "sentry",
            "комет",
            "короче",
            "an I",
            "c++",
            ":)",
        ] {
            assert!(!is_little(w), "expected Tier B: {w}");
        }
    }

    #[test]
    fn grammatical_gate_protects_pronoun_and_repairs_noun_slot() {
        let check = |spoken: &str, written: &str, text: &str, target: &str| {
            let start = text.find(target).unwrap();
            allows_match_str(spoken, written, text, start..start + target.len())
        };
        assert!(!check("I", "AI", "I think so.", "I"));
        assert!(!check("I", "AI", "I'm ready.", "I"));
        assert!(!check("I", "AI", "My friend and I left.", "I"));
        assert!(!check("I", "AI", "So I waited.", "I"));
        assert!(!check("I", "AI", "The book I read.", "I"));
        assert!(check("I", "AI", "We built an I model.", "I"));
        assert!(check("I", "AI", "Join the I startup.", "I"));
        assert!(!check("I", "AI", "Look at the I in ITEM", "I"));
        assert!(check("I", "AI", "Про I модели.", "I"));
        assert!(check("I", "AI", "это I модель", "I"));
        assert!(!check("I", "AI", "это I think", "I"));
        assert!(!check("I", "AI", "this I think", "I"));
        assert!(check("PR", "пиар", "открой PR", "PR"));
        assert!(check("пр", "PR", "пр", "пр"));
        assert!(check("ээ", "", "ну ээ да", "ээ"));
        assert!(check("по", "ПО", "Обновление нашего по прошло.", "по"));
        assert!(!check("по", "ПО", "Это наше по праву.", "по"));
    }

    #[test]
    fn guarded_positions_match_changed_little_words_only() {
        assert_eq!(guarded_positions("I", "AI"), vec![0]);
        assert_eq!(guarded_positions("the I", "the AI"), vec![1]);
        assert_eq!(guarded_positions("the I", "The AI"), vec![1]);
        assert_eq!(guarded_positions("это I", "это AI Lab"), vec![1]);
        assert_eq!(guarded_positions("новое по", "новое ПО"), vec![1]);
        assert!(guarded_positions("the the", "The The").is_empty());
        assert!(guarded_positions("hm labs", "Hmm Labs").is_empty());
        assert!(guarded_positions("in the cloud", "in the CloudKit").is_empty());
        assert!(guarded_positions("open a", "OpenAI").is_empty());
    }

    /// "my i. s." is no AI, and nobody but AI is an "I assistant".
    #[test]
    fn an_i_spelled_as_a_letter_is_no_ai() {
        let allowed = |text: &str, at: usize| allows_match_str("i", "AI", text, at..at + 1);
        assert!(allowed("written by i assistants", 11));
        assert!(allowed("ask the I assistant", 8));
        assert!(!allowed("Am I assistant coach now?", 3));
        assert!(!allowed("open it in my i. s. version", 14));
        assert!(!allowed("all your i. and the colors", 9));
        assert!(allowed("Then we ask the I. It knows.", 16));
    }

    /// An entry that deletes a hesitation deletes it, and only that.
    #[test]
    fn an_entry_that_deletes_a_hesitation_is_carried_out() {
        let check = |spoken: &str, text: &str, at: usize| {
            let start = text.char_indices().nth(at).unwrap().0;
            allows_match_str(spoken, "", text, start..start + spoken.len())
        };
        assert!(check("ну", "Выбери ну сегодня.", 7));
        assert!(check("э", "Это э важно.", 4));
        assert!(check("ээ", "Это ээ ээ важно.", 7));
        assert!(check("ну", "Это ну ну ну важно.", 4));
        assert!(!check("ну", "Ну и ну!", 0));
        assert!(!check("ну", "Ну, выбери сегодня.", 0));
        assert!(!check("ээ", "Ээ, напиши завтра.", 0));
        assert!(!check("ээ", "Это, ээ, важно.", 5));
        assert!(check("ээ", "Это важно ээ", 10));
        assert!(!check("ну", "Ну", 0));
        assert!(!check("ну", "Это важно, ну, для всех.", 11));
        assert!(!check("ну", "Да ну его.", 3));
        assert!(!check("ну", "Ну и ну!", 5));
        assert!(!check("не", "Он не пришёл.", 3));
    }

    /// "ё" as one character and as "е" with its dots are the same word.
    #[test]
    fn both_spellings_of_yo_are_the_same_neighbour() {
        for text in ["Добавь ещё I модель.", "Добавь еще\u{0308} I модель."]
        {
            let at = text.find('I').unwrap();
            assert!(allows_match_str("I", "AI", text, at..at + 1), "{text}");
        }
    }

    /// A letter taken out of the word that holds it, or named as its letter.
    #[test]
    fn a_letter_named_beside_its_word_stays_a_letter() {
        let allowed = |text: &str| {
            let at = text.find(" I ").unwrap() + 1;
            allows_match_str("i", "AI", text, at..at + 1)
        };
        for text in [
            "Remove the I from IT before you print it.",
            "Please drop the I from ITEM and read it again.",
            "The I of API stands for interface.",
        ] {
            assert!(!allowed(text), "{text}");
        }
        for text in [
            "We tried the I from IBM last week.",
            "Remove the I from our website.",
            "Compare the I from Intel with ours.",
            "The I of tomorrow is small.",
        ] {
            assert!(allowed(text), "{text}");
        }
    }
}
