//! Capitalization for app names in prose. Mirrors EverydayNames.swift.

use std::collections::HashSet;

use crate::clean::ENGLISH_MARKERS;
use crate::letters::{is_word_character, lowercase};
use crate::span;
use crate::spelled::ENGLISH;

/// Nothing else has these names.
const ALWAYS: &[(&str, &str)] = &[
    ("whatsapp", "WhatsApp"),
    ("instagram", "Instagram"),
    ("youtube", "YouTube"),
    ("linkedin", "LinkedIn"),
    ("github", "GitHub"),
    ("reddit", "Reddit"),
    ("tiktok", "TikTok"),
    ("facebook", "Facebook"),
];

/// Also ordinary words, so the word before has to show the name.
const GUARDED: &[(&str, &str)] = &[
    ("telegram", "Telegram"),
    ("codex", "Codex"),
    ("android", "Android"),
    ("twitter", "Twitter"),
    ("google", "Google"),
    ("mac", "Mac"),
];

/// A name follows these without an article: "from codex", "open telegram".
const LEADS: &[&str] = &[
    "in", "on", "from", "to", "with", "via", "into", "through", "for", "about", "and", "or", "use",
    "using", "open", "check", "ask", "like", "than", "remove",
];

/// Whose account it is: "my google account".
const OWNERS: &[&str] = &["my", "your", "our", "their", "his", "her"];

/// What only an app or a phone has: "android app".
const THINGS: &[&str] = &[
    "account", "accounts", "app", "apps", "phone", "phones", "version", "versions", "user",
    "users", "device", "devices", "build", "builds",
];

/// After "google" these make it a verb: "to google it".
const OBJECTS: &[&str] = &[
    "it",
    "this",
    "that",
    "them",
    "him",
    "her",
    "me",
    "us",
    "you",
    "for",
    "how",
    "what",
    "whether",
    "why",
    "where",
    "who",
    "when",
    "which",
    "a",
    "an",
    "the",
    "some",
    "something",
    "my",
    "your",
    "their",
    "our",
    "his",
];

/// After these "mac" is the number of a network card.
const NETWORK_WORDS: &[&str] = &["address", "addresses", "layer", "filter", "filtering"];

/// `taught` is what the person's own dictionary writes: a word that is small in
/// it stays small.
pub fn capitalize(text: &str, taught: &[&str]) -> String {
    let chars: Vec<char> = text.chars().collect();
    let words = words(&chars);
    if !words.iter().any(|word| is_a_name(&word.text)) {
        return text.to_string();
    }
    let small: HashSet<&str> = taught
        .iter()
        .flat_map(|written| written.split(|c| !is_word_character(c)))
        .collect();
    let spans = span::detect(text);
    let reads_as_english = words.iter().any(|word| {
        ENGLISH_MARKERS.contains(&word.text.as_str())
            || ENGLISH.contains(&word.text.as_str())
            || word.is_cyrillic()
    });
    let mut result = String::with_capacity(text.len());
    let mut cursor = 0;
    for (index, word) in words.iter().enumerate() {
        if !is_a_name(&word.text) || small.contains(word.text.as_str()) {
            continue;
        }
        let said: String = chars[word.start..word.end].iter().collect();
        let guarded = find(GUARDED, &word.text);
        // The first word of a sentence has its first capital already.
        let as_it_opens = guarded.is_none() && said == with_a_capital(&word.text);
        if !(said == word.text || as_it_opens)
            || !stands_alone(&chars, word)
            || spans.iter().any(|span| span.contains(word.start))
        {
            continue;
        }
        let before = index
            .checked_sub(1)
            .map(|at| &words[at])
            .filter(|before| only_spaces(&chars, before, word));
        let after = words
            .get(index + 1)
            .filter(|after| only_spaces(&chars, word, after));
        let mut end = word.end;
        let written = if let Some(name) = find(ALWAYS, &word.text) {
            name
        } else if let Some(name) = guarded {
            let is_food = words[index..]
                .iter()
                .take(3)
                .any(|word| word.text == "cheese");
            if !reads_as_english || is_food || !is_meant(&word.text, before, after) {
                continue;
            }
            name
        } else {
            let Some(after) = after.filter(|after| {
                !small.contains(after.text.as_str())
                    && stands_alone(&chars, after)
                    && chars[after.start..after.end].iter().collect::<String>() == "hunt"
            }) else {
                continue;
            };
            end = after.end;
            "Product Hunt"
        };
        result.extend(&chars[cursor..word.start]);
        result.push_str(written);
        cursor = end;
    }
    result.extend(&chars[cursor..]);
    result
}

fn find(names: &[(&str, &'static str)], word: &str) -> Option<&'static str> {
    names
        .iter()
        .find(|(small, _)| *small == word)
        .map(|(_, written)| *written)
}

fn is_a_name(word: &str) -> bool {
    word == "product" || find(ALWAYS, word).is_some() || find(GUARDED, word).is_some()
}

fn is_meant(name: &str, before: Option<&Word>, after: Option<&Word>) -> bool {
    let next = after.map_or("", |word| word.text.as_str());
    let previous = before.map_or("", |word| word.text.as_str());
    match name {
        "mac" => !NETWORK_WORDS.contains(&next) && previous != "big",
        "google" => {
            THINGS.contains(&next)
                || !OBJECTS.contains(&next)
                    && (OWNERS.contains(&previous)
                        || LEADS.contains(&previous) && !["to", "and", "or"].contains(&previous))
        }
        _ => {
            !(name == "codex" && next == "form")
                && (THINGS.contains(&next)
                    || LEADS.contains(&previous)
                    || before.is_some_and(Word::is_cyrillic))
        }
    }
}

struct Word {
    start: usize,
    end: usize,
    /// Lowercased.
    text: String,
}

impl Word {
    fn is_cyrillic(&self) -> bool {
        self.text
            .chars()
            .next()
            .is_some_and(|c| ('\u{0430}'..='\u{0451}').contains(&c))
    }
}

/// Runs of letters and digits. The dots of a "ё" can come as a character of
/// their own.
fn words(chars: &[char]) -> Vec<Word> {
    let mut result = Vec::new();
    let mut index = 0;
    while index < chars.len() {
        if !is_word_character(chars[index]) {
            index += 1;
            continue;
        }
        let start = index;
        while index < chars.len()
            && (is_word_character(chars[index])
                || ('\u{0300}'..='\u{036F}').contains(&chars[index]))
        {
            index += 1;
        }
        result.push(Word {
            start,
            end: index,
            text: lowercase(&chars[start..index].iter().collect::<String>()),
        });
    }
    result
}

fn with_a_capital(word: &str) -> String {
    let mut chars = word.chars();
    chars.next().map_or_else(String::new, |first| {
        first.to_uppercase().chain(chars).collect()
    })
}

/// Nothing but spaces between the two.
fn only_spaces(chars: &[char], first: &Word, second: &Word) -> bool {
    chars[first.end..second.start].iter().all(|&c| c == ' ')
}

/// No part of an address, a path or a longer name: not "telegram.org",
/// "codex-cli", "@android" or "mac's".
fn stands_alone(chars: &[char], word: &Word) -> bool {
    if word.start > 0 {
        let before = chars[word.start - 1];
        if !before.is_whitespace() && !"(\"\u{201C}\u{201E}\u{00AB}".contains(before) {
            return false;
        }
    }
    let Some(&after) = chars.get(word.end) else {
        return true;
    };
    after.is_whitespace()
        || ".,!?;:\u{2026})\"\u{201D}\u{00BB}".contains(after)
            && !chars
                .get(word.end + 1)
                .is_some_and(|&c| is_word_character(c))
}
