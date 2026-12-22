//! The words a question is built with and that say nothing about what is
//! looked for: "what did we decide about the lease" is a search for "decide"
//! and "lease".

use std::collections::HashSet;
use std::sync::OnceLock;

use crate::text::fold;

/// The list the Mac reads: a language and its words on each line.
const LISTS: &str = include_str!(
    "../../../Packages/DictationCore/Sources/DictationCore/Resources/recall-stop-words.tsv"
);

pub(crate) fn lists() -> &'static [(&'static str, HashSet<String>)] {
    static PARSED: OnceLock<Vec<(&str, HashSet<String>)>> = OnceLock::new();
    PARSED.get_or_init(|| {
        LISTS
            .lines()
            .filter_map(|line| line.split_once('\t'))
            .map(|(language, words)| (language, words.split(' ').map(fold).collect()))
            .collect()
    })
}

/// Which of these words to ignore. The language whose list explains most of
/// them decides; when several do equally well, only what they agree on is
/// ignored.
pub(crate) fn ignored<'a>(words: impl Iterator<Item = &'a str>) -> HashSet<&'a str> {
    let typed: HashSet<&str> = words.collect();
    let known: Vec<HashSet<&str>> = lists()
        .iter()
        .map(|(_, list)| {
            typed
                .iter()
                .copied()
                .filter(|word| list.contains(*word))
                .collect()
        })
        .collect();
    let most = known.iter().map(HashSet::len).max().unwrap_or(0);
    known
        .into_iter()
        .filter(|known| known.len() == most)
        .reduce(|one, two| one.intersection(&two).copied().collect())
        .unwrap_or_default()
}
