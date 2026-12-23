//! Shape: the same words as a list, tasks, a spec, an email or a post.
//!
//! A port of `ShapeRecipe` and `DeterministicRecipeShaper` from
//! `Packages/DictationCore/Sources/DictationCore/ShapeItRecipes.swift`. The
//! rules move words into lines and never drop one, so "Shorter", which needs
//! to know what matters, is offered only where a language model runs.

use crate::cyrillic::is_not_russian;

/// A form the words can take.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Recipe {
    Bullets,
    ActionItems,
    Spec,
    Email,
    Post,
}

impl Recipe {
    /// Every recipe the rules can follow, in the order they are offered.
    pub const ALL: [Recipe; 5] = [
        Recipe::Bullets,
        Recipe::ActionItems,
        Recipe::Spec,
        Recipe::Email,
        Recipe::Post,
    ];

    /// The name the interface and the fixtures use.
    pub fn name(self) -> &'static str {
        match self {
            Recipe::Bullets => "bullets",
            Recipe::ActionItems => "action_items",
            Recipe::Spec => "spec",
            Recipe::Email => "email",
            Recipe::Post => "post",
        }
    }

    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|recipe| recipe.name() == name)
    }
}

const LEADING_CONNECTORS: &[&str] = &[
    "and then ",
    "and ",
    "also, ",
    "also ",
    "then ",
    "first, ",
    "second, ",
    "third, ",
    "finally, ",
    "next, ",
    "plus ",
    "и потом ",
    "а также ",
    "также ",
    "во-первых, ",
    "во-вторых, ",
    "в-третьих, ",
    "потом ",
    "и ",
];

/// "Also" only before what is to be done, as in "ещё купи молоко". Elsewhere
/// it says how often, how many or not yet, and there it stays: "ещё раз",
/// "ещё три письма", "ещё не готово".
const CONNECTORS_BEFORE_A_VERB: &[&str] = &["ещё ", "еще "];

/// Say that something is to be done, wherever they stand in a sentence.
const DUTIES: &[&str] = &[
    "need to",
    "needs to",
    "have to",
    "should",
    "must",
    "let's",
    "todo",
    "to-do",
    "follow up",
    "i will",
    "we will",
    "i'll",
    "we'll",
    "please",
    "нужно",
    "нужен",
    "нужна",
    "нужны",
    "надо",
    "должен",
    "должна",
    "должны",
    "давай",
    "давайте",
    "не забыть",
    "пожалуйста",
];

/// Say it only where a sentence, or a new part of one, begins: "check the
/// tests" is a task, "the check came back clean" is not.
const OPENING_VERBS: &[&str] = &[
    "send",
    "fix",
    "check",
    "ship",
    "call",
    "email",
    "write",
    "schedule",
    "review",
    "update",
    "create",
    "add",
    "build",
    "deploy",
    "merge",
    "test",
    "prepare",
    "verify",
    "buy",
    "book",
    "ask",
    "сделать",
    "отправить",
    "проверить",
    "написать",
    "позвонить",
    "обновить",
    "исправить",
    "добавить",
    "согласовать",
    "купить",
    "забрать",
    "заказать",
    "спросить",
    "подготовить",
    "сделай",
    "отправь",
    "проверь",
    "напиши",
    "позвони",
    "обнови",
    "исправь",
    "добавь",
    "согласуй",
    "купи",
    "забери",
    "закажи",
    "спроси",
    "подготовь",
];

/// Where one sentence can start a second task.
const JOINTS: &[&str] = &[
    ", and then ",
    ", and ",
    ", then ",
    " and then ",
    " and ",
    ", а потом ",
    ", и ",
    " и ",
    "; ",
    ", ",
];

const GREETINGS: &[&str] = &[
    "hi",
    "hey",
    "hello",
    "dear",
    "привет",
    "здравствуй",
    "здравствуйте",
    "добрый",
    "доброе",
];
const SIGN_OFFS: &[&str] = &["best,", "thanks,", "regards,", "спасибо,", "с уважением"];
const ENGLISH_WORDS: &[&str] = &[
    "the", "and", "you", "your", "this", "with", "that", "please", "are", "thanks",
];

/// The words of `text` in the form of `recipe`.
pub fn shape(text: &str, recipe: Recipe) -> String {
    let text = text.trim();
    if text.is_empty() {
        return String::new();
    }
    match recipe {
        Recipe::Bullets => lines(items(text).iter(), "- "),
        Recipe::ActionItems => action_items(text),
        Recipe::Spec => spec(text),
        Recipe::Email => email(text),
        Recipe::Post => post(text),
    }
}

fn lines<'a>(items: impl Iterator<Item = &'a String>, mark: &str) -> String {
    items
        .map(|item| format!("{mark}{}", as_item(item)))
        .collect::<Vec<_>>()
        .join("\n")
}

fn action_items(text: &str) -> String {
    let found: Vec<String> = sentences(text).iter().flat_map(|one| tasks(one)).collect();
    let source = if found.is_empty() { items(text) } else { found };
    lines(source.iter(), "- [ ] ")
}

fn spec(text: &str) -> String {
    let all = sentences(text);
    let Some((subject, rest)) = all.split_first() else {
        return text.to_string();
    };
    let (mut points, mut steps) = (Vec::new(), Vec::new());
    for sentence in rest {
        let found = tasks(sentence);
        if found.is_empty() {
            points.push(sentence.clone());
        } else {
            steps.extend(found);
        }
    }
    let mut sections = vec![if subject.chars().count() <= 80 {
        format!("# {}", without_full_stop(subject))
    } else {
        subject.clone()
    }];
    if !points.is_empty() {
        sections.push(lines(points.iter(), "- "));
    }
    if !steps.is_empty() {
        sections.push(lines(steps.iter(), "- [ ] "));
    }
    sections.join("\n\n")
}

fn email(text: &str) -> String {
    let lower = text.to_lowercase();
    let all = sentences(text);
    let body = if all.len() >= 4 {
        let middle = all.len() / 2;
        format!("{}\n\n{}", all[..middle].join(" "), all[middle..].join(" "))
    } else {
        text.to_string()
    };

    // A greeting in a language that was not spoken is worse than none.
    let polite = if mostly_cyrillic(text) {
        (!is_not_russian(text)).then_some(("Привет,", "Спасибо,"))
    } else {
        looks_english(&lower).then_some(("Hi,", "Best,"))
    };
    let greets = GREETINGS.iter().any(|word| starts(&lower, word));
    let signs_off = SIGN_OFFS.iter().any(|word| lower.contains(word));

    let mut parts = Vec::new();
    if let Some((greeting, _)) = polite.filter(|_| !greets) {
        parts.push(greeting.to_string());
    }
    parts.push(body);
    if let Some((_, sign_off)) = polite.filter(|_| !signs_off) {
        parts.push(sign_off.to_string());
    }
    parts.join("\n\n")
}

fn post(text: &str) -> String {
    let all = sentences(text);
    if all.len() < 2 {
        return text.to_string();
    }
    let mut paragraphs = vec![all[0].clone()];
    paragraphs.extend(all[1..].chunks(2).map(|pair| pair.join(" ")));
    paragraphs.join("\n\n")
}

// MARK: - Tasks

/// The tasks in a sentence, each on its own, or none.
fn tasks(sentence: &str) -> Vec<String> {
    if !is_task(sentence) {
        return Vec::new();
    }
    let mut found = Vec::new();
    let mut rest = sentence;
    let mut from = 0;
    while from < rest.len() {
        let Some(joint) = JOINTS
            .iter()
            .find(|joint| rest[from..].starts_with(**joint))
        else {
            from += rest[from..].chars().next().map_or(1, char::len_utf8);
            continue;
        };
        let after = from + joint.len();
        if from > 0 && opens_with_verb(&rest[after..].to_lowercase()) {
            found.push(rest[..from].to_string());
            rest = &rest[after..];
            from = 0;
        } else {
            from = after;
        }
    }
    found.push(rest.to_string());
    found
}

fn is_task(sentence: &str) -> bool {
    let lower = sentence.to_lowercase().replace('’', "'");
    opens_with_verb(&without_connector(&lower))
        || DUTIES.iter().any(|words| contains_words(&lower, words))
}

fn opens_with_verb(lower: &str) -> bool {
    OPENING_VERBS.iter().any(|verb| starts(lower, verb))
}

fn starts(text: &str, words: &str) -> bool {
    text.strip_prefix(words)
        .is_some_and(|rest| !rest.chars().next().is_some_and(char::is_alphanumeric))
}

/// Whole words only: "надо" is not in "надолго", nor "test" in "latest".
fn contains_words(text: &str, words: &str) -> bool {
    text.match_indices(words).any(|(at, _)| {
        let before = text[..at].chars().next_back();
        let after = text[at + words.len()..].chars().next();
        !before.is_some_and(char::is_alphanumeric) && !after.is_some_and(char::is_alphanumeric)
    })
}

// MARK: - Sentences

fn sentences(text: &str) -> Vec<String> {
    let mut found = Vec::new();
    let mut current = String::new();
    let mut keep = |piece: &mut String| {
        let whole = piece.trim();
        if !whole.is_empty() {
            found.push(whole.to_string());
        }
        piece.clear();
    };
    let mut rest = text.chars().peekable();
    while let Some(letter) = rest.next() {
        if letter == '\n' {
            keep(&mut current);
            continue;
        }
        current.push(letter);
        let ends = matches!(letter, '.' | '!' | '?');
        if ends && rest.peek().is_none_or(|next| next.is_whitespace()) {
            keep(&mut current);
        }
    }
    keep(&mut current);
    found
}

/// Sentences, or what one sentence lists. Two parts are not a list:
/// "however, I agree" is one thought.
fn items(text: &str) -> Vec<String> {
    let all = sentences(text);
    if all.len() != 1 {
        return all;
    }
    let parts: Vec<String> = text
        .split([',', ';'])
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .map(str::to_string)
        .collect();
    if parts.len() >= 3 {
        parts
    } else {
        all
    }
}

/// As a line of a list: no "and then" before it and no full stop after.
fn as_item(text: &str) -> String {
    let item = without_connector(text);
    let item = without_full_stop(&item);
    let mut letters = item.chars();
    match letters.next() {
        Some(first) => first.to_uppercase().collect::<String>() + letters.as_str(),
        None => String::new(),
    }
}

fn without_full_stop(text: &str) -> &str {
    match text.strip_suffix('.') {
        Some(rest) if !rest.ends_with('.') => rest,
        _ => text,
    }
}

fn without_connector(text: &str) -> String {
    let lower = text.to_lowercase();
    let after = |connector: &str| -> Option<String> {
        if !lower.starts_with(connector) {
            return None;
        }
        let rest: String = text.chars().skip(connector.chars().count()).collect();
        let rest = rest.trim();
        (!rest.is_empty()).then(|| rest.to_string())
    };
    let joined = LEADING_CONNECTORS.iter().find_map(|one| after(one));
    let more = || {
        CONNECTORS_BEFORE_A_VERB
            .iter()
            .find_map(|one| after(one))
            .filter(|rest| opens_with_verb(&rest.to_lowercase()))
    };
    joined.or_else(more).unwrap_or_else(|| text.to_string())
}

// MARK: - Languages

/// By its small words; a text with none of them passes when nothing in it is
/// spelled as English is not.
fn looks_english(lower: &str) -> bool {
    ENGLISH_WORDS.iter().any(|word| contains_words(lower, word))
        || !lower
            .chars()
            .any(|letter| letter.is_alphabetic() && !letter.is_ascii())
}

fn mostly_cyrillic(text: &str) -> bool {
    let cyrillic = text
        .chars()
        .filter(|letter| ('\u{0400}'..='\u{04FF}').contains(letter))
        .count();
    let latin = text.chars().filter(char::is_ascii_alphabetic).count();
    cyrillic > latin
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every word of `text` is still there, in any order and any case.
    fn keeps_every_word(text: &str, shaped: &str) -> bool {
        let words = |from: &str| -> Vec<String> {
            from.to_lowercase()
                .split(|letter: char| !letter.is_alphanumeric())
                .filter(|word| !word.is_empty())
                .map(str::to_string)
                .collect()
        };
        let kept = words(shaped);
        const JOINERS: [&str; 6] = ["and", "then", "also", "и", "потом", "а"];
        words(text)
            .iter()
            .all(|word| kept.contains(word) || JOINERS.contains(&word.as_str()))
    }

    /// Tasks are picked out of a text, so that recipe leaves the rest behind.
    #[test]
    fn no_other_recipe_loses_a_word() {
        for text in [
            "We finished the desktop build. Next we need to verify the installer. Also update the notes before Friday.",
            "Купи молоко, забери посылку и позвони маме. Погода сегодня хорошая.",
            "Ещё раз Петр придёт. Ещё три письма без ответа. Еще не готово.",
            "One thought, without a list.",
        ] {
            for recipe in Recipe::ALL
                .into_iter()
                .filter(|one| *one != Recipe::ActionItems)
            {
                let shaped = shape(text, recipe);
                assert!(keeps_every_word(text, &shaped), "{}: {shaped}", recipe.name());
            }
        }
    }

    #[test]
    fn one_sentence_gives_several_tasks() {
        assert_eq!(
            shape(
                "Send the invoice, call Anna and book a table.",
                Recipe::ActionItems
            ),
            "- [ ] Send the invoice\n- [ ] Call Anna\n- [ ] Book a table"
        );
        assert_eq!(
            shape("The check came back clean.", Recipe::ActionItems),
            "- [ ] The check came back clean"
        );
    }

    #[test]
    fn a_greeting_is_only_in_the_language_spoken() {
        assert!(shape("The build is ready.", Recipe::Email).starts_with("Hi,"));
        assert!(shape("Сборка готова.", Recipe::Email).starts_with("Привет,"));
        assert_eq!(
            shape("Das Gerät läuft wieder.", Recipe::Email),
            "Das Gerät läuft wieder."
        );
    }

    #[test]
    fn names_are_read_back() {
        for recipe in Recipe::ALL {
            assert_eq!(Recipe::named(recipe.name()), Some(recipe));
        }
        assert_eq!(Recipe::named("shorten"), None);
    }
}
