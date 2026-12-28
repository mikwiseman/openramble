//! Known Latin spellings of Russian snippet names. See SnippetSpelling.swift.

use crate::snippets::{composed, VoiceSnippet};
use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

static LATIN: LazyLock<HashMap<&str, &str>> = LazyLock::new(|| {
    let table = include_str!(
        "../../../Packages/DictationCore/Sources/DictationCore/Resources/snippet-spellings.tsv"
    );
    let mut result = HashMap::new();
    for line in table.lines() {
        let mut words = line.split('\t');
        if let Some(spelling) = words.next() {
            for spoken in words {
                result.insert(spoken, spelling);
            }
        }
    }
    result
});

/// Leave priority, boundaries and protected spans to the usual matcher.
/// Never guess between two triggers or override an explicit one.
pub(crate) fn add_aliases(active: &mut Vec<VoiceSnippet>, text: &str) {
    if !text.bytes().any(|b| b.is_ascii_alphabetic()) {
        return;
    }
    let lower = text.to_lowercase();
    // Only add aliases for separate words. A short path or address
    // containing the same letters need not be a protected span.
    let mut input = HashSet::new();
    let mut embedded = HashSet::new();
    for token in lower.split_whitespace() {
        let word = token.trim_matches(|c| ".,!?;:…()«»“”\"".contains(c));
        if word.bytes().all(|c| c.is_ascii_alphabetic()) {
            input.insert(word);
        } else {
            embedded.extend(
                word.split(|c: char| !c.is_ascii_alphabetic())
                    .filter(|s| !s.is_empty()),
            );
        }
    }
    input.retain(|word| !embedded.contains(word));
    // A word like "link" in English prose needs an explicit trigger.
    let allow_single = text.chars().any(crate::cyrillic::is_russian_letter)
        || text.split_whitespace().nth(1).is_none();
    let mut taken = HashSet::new();
    let mut aliases = Vec::new();
    let mut seen = HashMap::new();
    for snippet in active.iter() {
        let trigger = snippet.trigger.to_lowercase();
        let words: Vec<_> = trigger.split_whitespace().collect();
        taken.insert(composed(&trigger));
        let alternate: Vec<_> = words
            .iter()
            .map(|&word| match LATIN.get(composed(word).as_str()) {
                Some(&spelling) if input.contains(spelling) => spelling,
                _ => word,
            })
            .collect();
        if words != alternate && (allow_single || words.len() > 1) {
            let trigger = alternate.join(" ");
            if let Some(previous) = seen.insert(composed(&trigger), &snippet.expansion) {
                if previous != &snippet.expansion {
                    taken.insert(composed(&trigger));
                }
                continue;
            }
            aliases.push(VoiceSnippet {
                trigger,
                ..snippet.clone()
            });
        }
    }
    active.extend(
        aliases
            .into_iter()
            .filter(|a| !taken.contains(&composed(&a.trigger))),
    );
}
