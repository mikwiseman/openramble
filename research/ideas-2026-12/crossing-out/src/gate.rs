//! Decides which words go, from how sure the net is. It is made to miss a
//! correction rather than to take a word that was meant.

use crate::words::{is_spoken, QUOTES};

/// How sure the net has to be of a run of words, on average.
const SURE: f32 = 0.95;
/// And of the least sure word in it.
const SURE_OF_EACH: f32 = 0.7;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Language {
    English,
    Russian,
}

impl Language {
    /// Words that take something back, or fill the time until the right one.
    fn cues(self) -> &'static [&'static str] {
        match self {
            Language::English => &[
                "no",
                "wait",
                "sorry",
                "mean",
                "meant",
                "rather",
                "actually",
                "oops",
                "oh",
                "make",
                "scratch",
                "correction",
                "uh",
                "um",
                "hmm",
                "instead",
            ],
            Language::Russian => &[
                "нет",
                "ой",
                "точнее",
                "вернее",
                "погоди",
                "подожди",
                "извини",
                "прости",
                "хотя",
                "имею",
                "смысле",
                "есть",
                "стой",
                "тьфу",
                "лучше",
                "давай",
            ],
        }
    }
}

/// Whether any word of this text could go, however sure the net is. Most texts
/// have no such word, and the net need not be asked.
pub fn can_open(words: &[&str], language: Language) -> bool {
    let mut spoken: Vec<String> = spoken(words).collect();
    let cue = spoken.iter().any(|word| is_cue(word, language));
    spoken.sort_unstable();
    cue || spoken.windows(2).any(|pair| pair[0] == pair[1])
}

/// Which words go. A run of words goes as a whole or not at all, and only when
/// it holds a word that takes something back, or when the words after it start
/// as it does.
pub fn goes(words: &[&str], chances: &[f32], language: Language) -> Vec<bool> {
    let mut goes = vec![false; words.len()];
    let mut index = 0;
    while index < words.len() {
        if !is_spoken(words[index]) || chances[index] < 0.5 {
            index += 1;
            continue;
        }
        // Signs between the words belong to the run, signs after it do not.
        let mut last = index;
        let mut next = index;
        while next < words.len() && (!is_spoken(words[next]) || chances[next] >= 0.5) {
            if is_spoken(words[next]) {
                last = next;
            }
            next += 1;
        }
        if is_sure(&words[index..=last], &chances[index..=last])
            && !is_quoted(words, index, last)
            && takes_back(&words[index..=last], &words[next..], language)
        {
            goes[index..=last].fill(true);
        }
        index = next;
    }
    goes
}

fn is_sure(run: &[&str], chances: &[f32]) -> bool {
    let chances: Vec<f32> = run
        .iter()
        .zip(chances)
        .filter(|(word, _)| is_spoken(word))
        .map(|(_, chance)| *chance)
        .collect();
    let average = chances.iter().sum::<f32>() / chances.len() as f32;
    average >= SURE && chances.iter().all(|&chance| chance >= SURE_OF_EACH)
}

/// "Replace «sorry» with «thanks»" speaks about the word, and takes nothing back.
fn is_quoted(words: &[&str], first: usize, last: usize) -> bool {
    let (Some(before), Some(after)) = (first.checked_sub(1), words.get(last + 1)) else {
        return false;
    };
    QUOTES.contains(&(words[before], after))
}

fn takes_back(run: &[&str], after: &[&str], language: Language) -> bool {
    let first = spoken(run).next();
    spoken(run).any(|word| is_cue(&word, language)) || first == spoken(after).next()
}

fn is_cue(word: &str, language: Language) -> bool {
    language.cues().contains(&word)
}

fn spoken<'a>(words: &'a [&str]) -> impl Iterator<Item = String> + 'a {
    words
        .iter()
        .filter(|word| is_spoken(word))
        .map(|word| word.to_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;
    use Language::{English, Russian};

    /// The words, with a chance written behind those that may go.
    fn left(text: &str, language: Language) -> String {
        let (words, chances): (Vec<&str>, Vec<f32>) = text
            .split(' ')
            .map(|word| match word.split_once('=') {
                Some((word, chance)) => (word, chance.parse().unwrap()),
                None => (word, 0.0),
            })
            .unzip();
        let goes = goes(&words, &chances, language);
        assert!(can_open(&words, language) || !goes.contains(&true));
        let left = words.iter().zip(goes).filter(|(_, goes)| !goes);
        left.map(|(word, _)| *word).collect::<Vec<_>>().join(" ")
    }

    #[test]
    fn a_word_that_takes_back_opens_it() {
        assert_eq!(left("at ten=1 , no=1 , eleven", English), "at , eleven");
        assert_eq!(left("в шесть=1 Ой=1 в семь", Russian), "в в семь");
        assert_eq!(
            left("at ten=1 , then=1 , eleven", English),
            "at ten , then , eleven"
        );
        assert_eq!(
            left("at ten=1 , нет=1 , eleven", English),
            "at ten , нет , eleven"
        );
    }

    #[test]
    fn a_repeated_start_opens_it() {
        assert_eq!(left("to=1 Anna=1 to Peter", English), "to Peter");
        assert_eq!(left("To=1 the=1 , to the left", English), ", to the left");
        assert_eq!(
            left("we need Anna=1 and=1 Peter", English),
            "we need Anna and Peter"
        );
    }

    #[test]
    fn only_when_sure_of_the_run_and_of_each_word() {
        assert_eq!(
            left("at ten=0.94 no=0.95 eleven", English),
            "at ten no eleven"
        );
        assert_eq!(left("at ten=0.96 no=0.95 eleven", English), "at eleven");
        assert_eq!(
            left("a=0.69 b=1 c=1 d=1 e=1 f=1 g=1 no=1 h", English),
            "a b c d e f g no h"
        );
    }

    #[test]
    fn the_last_words_may_go_when_a_cue_is_among_them() {
        assert_eq!(left("send it , sorry=1 .", English), "send it , .");
        assert_eq!(left("send it=1 .", English), "send it .");
    }

    #[test]
    fn a_word_between_quotes_is_meant() {
        assert_eq!(
            left("say « sorry=1 » twice", English),
            "say « sorry » twice"
        );
        assert_eq!(
            left("say \" sorry=1 , sorry=1 \" twice", English),
            "say \" sorry , sorry \" twice"
        );
        assert_eq!(
            left("to « Anna=1 »=1 , no=1 , « Peter »", English),
            "to « , « Peter »"
        );
    }

    #[test]
    fn a_text_without_cue_and_repeat_needs_no_net() {
        assert!(!can_open(&["Send", "it", "to", "Anna", ".", "."], English));
        assert!(can_open(&["The", "one", "in", "the", "box"], English));
        assert!(can_open(&["No", "."], English));
        assert!(!can_open(&["No", "."], Russian));
    }
}
