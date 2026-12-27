//! The same exact-match and learning checks as LittleWords.swift.
//! Use character offsets throughout, including for mixed-script phrases.
use std::collections::HashSet;
use std::sync::LazyLock;

static LISTED: LazyLock<HashSet<&str>> = LazyLock::new(|| {
    include_str!("../../../Packages/DictationCore/Sources/DictationCore/Resources/little-words.txt")
        .lines()
        .collect()
});

fn fold(word: &str) -> String {
    word.to_lowercase()
        .replace('ё', "е")
        .replace("е\u{0308}", "е")
        .replace('’', "'")
}

pub(crate) fn little(word: &str) -> bool {
    let word = word.trim();
    !word.is_empty()
        && ((word.chars().count() <= 2 && word.chars().all(char::is_alphabetic))
            || LISTED.contains(fold(word).as_str()))
}

/// A phrase may be a learned correction padded with unchanged neighbours.
/// Only changed slots require grammatical evidence in the new sentence.
pub(crate) fn guarded_positions(spoken: &str, written: &str) -> Vec<usize> {
    if little(spoken) {
        return vec![0];
    }
    if !spoken.contains(char::is_whitespace) {
        return vec![];
    }
    let before: Vec<_> = spoken.split_whitespace().collect();
    let after: Vec<_> = written.split_whitespace().collect();
    if before.len() == after.len() {
        let context = before.iter().zip(&after).any(|(a, b)| a == b);
        return (0..before.len())
            .filter(|&i| {
                before[i] != after[i]
                    && (context || after[i].chars().skip(1).any(char::is_uppercase))
                    && little(before[i])
            })
            .collect();
    }
    if after.len() > before.len() {
        let i = before
            .iter()
            .zip(&after)
            .take_while(|(a, b)| a == b)
            .count();
        if i < before.len() && little(before[i]) && after.ends_with(&before[i + 1..]) {
            return vec![i];
        }
    }
    vec![]
}

pub(crate) fn allows_phrase(
    positions: &[usize],
    written: &str,
    text: &[char],
    start: usize,
    end: usize,
) -> bool {
    if positions.is_empty() {
        return true;
    }
    let mut cursor = start;
    let mut index = 0;
    for &position in positions {
        loop {
            while cursor < end && text[cursor].is_whitespace() {
                cursor += 1;
            }
            if cursor == end {
                return false;
            }
            let word = cursor;
            while cursor < end && !text[cursor].is_whitespace() {
                cursor += 1;
            }
            index += 1;
            if index == position + 1 {
                if !allows_match(text, word, cursor, written) {
                    return false;
                }
                break;
            }
        }
    }
    true
}

fn neighbor(text: &[char], edge: usize, before: bool) -> Option<(usize, usize)> {
    let mut cursor = edge;
    let step = |i: usize| {
        if before {
            i.checked_sub(1)
        } else {
            (i < text.len()).then_some(i)
        }
    };
    while let Some(i) = step(cursor) {
        if !matches!(text[i], ' ' | '\t') {
            break;
        }
        cursor = if before { i } else { i + 1 };
    }
    if cursor == edge {
        return None;
    }
    let edge = cursor;
    while let Some(i) = step(cursor) {
        // The two dots in a decomposed ё belong to the preceding letter.
        let dots = text[i] == '\u{0308}' && i > 0 && matches!(text[i - 1], 'е' | 'Е');
        if !text[i].is_alphanumeric() && !dots {
            break;
        }
        cursor = if before { i } else { i + 1 };
    }
    let (start, end) = if before {
        (cursor, edge)
    } else {
        (edge, cursor)
    };
    (start < end).then_some((start, end))
}

fn cyrillic(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| ('а'..='я').contains(&c))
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
    let after = text[end];
    if matches!(after, '\'' | '\u{2019}' | '-' | '/') {
        return true;
    }
    if after == '.' {
        if text.get(end + 1).is_some_and(|c| c.is_alphanumeric()) {
            return true;
        }
        // A single letter followed by a stop and more lowercase text is being spelled.
        if end - start == 1
            && text[end + 1..]
                .iter()
                .find(|&&c| c != ' ' && c != '\t')
                .is_some_and(|c| c.is_lowercase())
        {
            return true;
        }
    }
    false
}

pub(crate) fn allows_match(text: &[char], start: usize, end: usize, written: &str) -> bool {
    if touches_joining(text, start, end, false) {
        return false;
    }
    let key = fold(&text[start..end].iter().collect::<String>());
    let word = |(s, e): (usize, usize)| fold(&text[s..e].iter().collect::<String>());
    let prev_span = neighbor(text, start, true);
    let prev = prev_span.map(word).unwrap_or_default();
    let next_span = neighbor(text, end, false);
    let next = next_span.map(word).unwrap_or_default();
    let next2_span = next_span.and_then(|(_, e)| neighbor(text, e, false));
    let next2 = next2_span.map(word);
    // Do not strand punctuation. Cleanup handles pauses between commas.
    if written.is_empty() && HESITATIONS.contains(&key.as_str()) {
        let saying = key == "ну"
            && (matches!(prev.as_str(), "да" | "и")
                || (next == "и" && next2.as_deref() == Some("ну")));
        return (prev_span.is_some() || next_span.is_some())
            && (prev_span.is_some() || start == 0)
            && (next_span.is_some() || end == text.len())
            && !saying;
    }
    if prev == key {
        return false;
    }
    let pair = !LISTED.contains(key.as_str()) && key.chars().count() == 2;
    if pair
        && (written.is_empty()
            || (!key.contains(|c: char| "aeiouyаеиоуыэюя".contains(c))
                && text[..start]
                    .iter()
                    .chain(&text[end..])
                    .all(|c| c.is_whitespace()))
            || (key.chars().all(|c| c.is_ascii_lowercase())
                && cyrillic(&prev)
                && (next.is_empty() || cyrillic(&next))))
    {
        return true;
    }
    if key == "i"
        && matches!(next.as_str(), "assistant" | "assistants")
        && !matches!(prev.as_str(), "am" | "was")
    {
        return true;
    }
    if ENGLISH_DETERMINERS.contains(&prev.as_str())
        && (pair || ENGLISH_TARGETS.contains(&key.as_str()))
    {
        let next = next.as_str();
        if key == "i" {
            if next == "in"
                || ENGLISH_FIRST_PERSON_VERBS.contains(&next)
                || ENGLISH_SYMBOL_NOUNS.contains(&next)
            {
                return false;
            }
            if prev == "the"
                && (ENGLISH_LOCATIVE_PREPOSITIONS.contains(&next)
                    || (next == "and" && next2.as_deref().is_some_and(is_english_letter_or_roman)))
            {
                return false;
            }
            // "Remove the I from IT" and "the I of API" name the letter.
            if matches!(next, "of" | "from") {
                let whole = next2_span.map_or(&[][..], |(s, e)| &text[s..e]);
                if whole.len() >= 2
                    && whole.contains(&'I')
                    && whole.iter().all(|c| c.is_uppercase())
                {
                    let taken_out = prev_span
                        .and_then(|(s, _)| neighbor(text, s, true))
                        .is_some_and(|span| ENGLISH_REMOVALS.contains(&word(span).as_str()));
                    if next == "of" || taken_out {
                        return false;
                    }
                }
            }
        }
        if key == "it" && english_starts_it_clause(next) {
            return false;
        }
        if key == "us" && english_starts_us_phrase(next, next2.as_deref()) {
            return false;
        }
        if key == "or" && english_names_or_keyword(next) {
            return false;
        }
        return true;
    }
    if ENGLISH_CROSS_SCRIPT.contains(&key.as_str()) && cyrillic(&prev) && cyrillic(&next) {
        return key != "i" || !is_russian_numbered_noun(&prev);
    }
    if key == "по"
        && (RUSSIAN_OBLIQUE.contains(&prev.as_str()) || RUSSIAN_NEUTER.contains(&prev.as_str()))
    {
        return !russian_po_governs(&next);
    }
    RUSSIAN_PREPOSITIONS.contains(&key.as_str())
        && (RUSSIAN_OBLIQUE.contains(&prev.as_str())
            || (next.is_empty() && RUSSIAN_NEUTER.contains(&prev.as_str())))
}

fn is_english_letter_or_roman(word: &str) -> bool {
    (word.len() == 1 && word.bytes().all(|c| c.is_ascii_lowercase()))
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
    LISTED.contains(next) || ENGLISH_OR_KEYWORD_NOUNS.contains(&next)
}

fn russian_po_governs(word: &str) -> bool {
    if !cyrillic(word) || word.chars().count() < 2 || RUSSIAN_PO_UNGOVERNED.contains(&word) {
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
