use std::collections::{HashMap, HashSet};
use std::hash::{BuildHasherDefault, Hasher};
use std::ops::Range;

use crate::sound::{Name, Words};
use crate::text::{fold, words};
use crate::{passage, stop_words, Document, Found};

/// How many related results are worth reading.
const RELATED: usize = 6;
/// Two words are close when they share this much of their three-letter
/// pieces: "договора" and "договор", "Kuberntes" and "Kubernetes".
const CLOSENESS: f64 = 0.5;
/// A related text holds at least this share of what was asked and is said
/// anywhere, counted by how rare the words are. One common word out of five
/// is not an answer.
const COVERAGE: f64 = 0.3;
const SATURATION: f64 = 1.5;
const LENGTH_WEIGHT: f64 = 0.75;
/// Spelled this much like the query comes before what only sounds like it.
const SPELLED_ALIKE: f64 = 0.85;
/// How many texts that only sound like the query are worth reading.
const MISHEARD: usize = 3;
/// Of two words that sound equally close the rarer one is more likely a name
/// that was misheard: what being said in twice as many texts takes off.
const COMMON: f64 = 0.01;

/// Searches `documents` for `query`.
pub fn find(documents: &[Document], query: &str) -> Found {
    let (terms, adjacent) = search_terms(query);
    let terms: Vec<String> = terms.into_iter().map(fold).collect();
    if terms.is_empty() || documents.is_empty() {
        return Found::default();
    }
    let folded: Vec<String> = documents
        .iter()
        .map(|document| match document.title.is_empty() {
            true => fold(&document.text),
            false => fold(&format!("{}\n{}", document.title, document.text)),
        })
        .collect();
    let holds_all = |text: &String| terms.iter().all(|term| text.contains(term.as_str()));

    let mut exact: Vec<usize> = (0..documents.len())
        .filter(|at| holds_all(&folded[*at]))
        .collect();
    exact.sort_by(|one, two| newer_first(&documents[*one], &documents[*two]));
    let known: HashSet<usize> = exact.iter().copied().collect();
    let library = Library::read(&folded);
    let terms_said: Vec<String> = terms.iter().map(|term| word(term)).collect();
    let mut asked: Vec<Asked> = Vec::new();
    for term in terms_said.iter().filter(|term| !term.is_empty()) {
        if asked.iter().all(|known| known.term != *term) {
            asked.push(Asked::new(term.clone()));
        }
    }
    let (spelled, weights) = related(documents, &library, &mut asked, &known);
    let is_there = asked.iter().all(|one| library.has(&one.term));
    let names = names(&terms_said, &asked, is_there);
    let holding = library.holding();
    let small = library.small(&holding);
    let misheard = misheard(
        documents, &library, &holding, &small, &asked, &names, &known,
    );
    let related = together(spelled, misheard);
    let clues = Clues {
        weights,
        names,
        small,
    };
    Found {
        exact: exact
            .into_iter()
            .map(|at| passage::exact(&documents[at], &terms, adjacent))
            .collect(),
        related: related
            .into_iter()
            .map(|at| passage::related(&documents[at], &clues))
            .collect(),
    }
}

/// Dropping "with" from "call with Anna" must not create the phrase "call Anna".
fn search_terms(query: &str) -> (Vec<&str>, bool) {
    let typed: Vec<&str> = query.split_whitespace().map(bare).collect();
    let words: Vec<String> = typed.iter().map(|term| word(&fold(term))).collect();
    let ignored = stop_words::ignored(words.iter().map(String::as_str));
    let left: Vec<&str> = typed
        .iter()
        .zip(&words)
        .filter(|(_, word)| !word.is_empty() && !ignored.contains(word.as_str()))
        .map(|(term, _)| *term)
        .collect();
    if left.is_empty() {
        let adjacent = typed.len() == 2;
        return (typed, adjacent);
    }
    let adjacent = typed.windows(2).any(|pair| pair == left);
    (left, adjacent)
}

/// A typed word without the marks a sentence puts around it: "lease?" is a
/// search for "lease", and "C++" is still "C++".
fn bare(typed: &str) -> &str {
    let bare = typed.trim_matches(|mark| ".,;:!?…¿¡\"'«»“”„‘’()[]{}".contains(mark));
    match bare.is_empty() {
        true => typed,
        false => bare,
    }
}

/// A folded term as the library keeps it: without punctuation.
fn word(term: &str) -> String {
    term.chars().filter(|c| c.is_alphanumeric()).collect()
}

fn newer_first(one: &Document, two: &Document) -> std::cmp::Ordering {
    two.created_at_ms
        .cmp(&one.created_at_ms)
        .then_with(|| one.id.cmp(&two.id))
}

/// Counting the words of a library is most of a search, and nobody chooses
/// them to make it slow: a few multiplications instead of the usual hash.
#[derive(Default)]
struct Quick(u64);

impl Hasher for Quick {
    fn write(&mut self, bytes: &[u8]) {
        for part in bytes.chunks(8) {
            let mut eight = [0; 8];
            eight[..part.len()].copy_from_slice(part);
            let mixed = self.0.rotate_left(5) ^ u64::from_le_bytes(eight);
            self.0 = mixed.wrapping_mul(0x517C_C1B7_2722_0A95);
        }
    }

    fn finish(&self) -> u64 {
        self.0 ^ (self.0 >> 32)
    }
}

/// Every word of the library once, and each text as the numbers of its words.
struct Library<'a> {
    words: Vec<&'a str>,
    said: Vec<u32>,
    /// Where in `said` each text ends.
    ends: Vec<usize>,
}

impl<'a> Library<'a> {
    fn read(folded: &'a [String]) -> Self {
        let mut numbers: HashMap<&str, u32, BuildHasherDefault<Quick>> = HashMap::default();
        let mut library = Self {
            words: Vec::new(),
            said: Vec::new(),
            ends: Vec::with_capacity(folded.len()),
        };
        for text in folded {
            for word in words(text) {
                let number = *numbers.entry(word).or_insert_with(|| {
                    library.words.push(word);
                    library.words.len() as u32 - 1
                });
                library.said.push(number);
            }
            library.ends.push(library.said.len());
        }
        library
    }

    /// Whether this word is said here, if with another ending: most of the two
    /// words is the same beginning.
    fn has(&self, term: &str) -> bool {
        self.words.iter().any(|word| {
            let same = term.chars().zip(word.chars());
            let same = same.take_while(|(one, other)| one == other).count();
            let longest = term.chars().count().max(word.chars().count());
            same * 10 >= longest * 8
        })
    }

    fn texts(&self) -> impl Iterator<Item = &[u32]> {
        let mut from = 0;
        self.ends.iter().map(move |end| {
            let text = &self.said[from..*end];
            from = *end;
            text
        })
    }

    /// How many texts hold each word.
    fn holding(&self) -> Vec<u32> {
        let mut holding = vec![0; self.words.len()];
        let mut last = vec![usize::MAX; self.words.len()];
        for (at, text) in self.texts().enumerate() {
            for word in text.iter().map(|word| *word as usize) {
                if last[word] != at {
                    last[word] = at;
                    holding[word] += 1;
                }
            }
        }
        holding
    }

    /// The words that sentences are built with, those of them that are said
    /// here again and again.
    fn small(&self, holding: &[u32]) -> HashSet<String> {
        let often = 1 + self.ends.len() as u32 / 200;
        let words = self.words.iter().zip(holding);
        words
            .filter(|(word, texts)| **texts > often && stop_words::is_one(word))
            .map(|(word, _)| word.to_string())
            .collect()
    }
}

/// The closest texts that are not in `exact`, each with the share of the query
/// it holds, and how much each word of the library says about the query.
fn related(
    documents: &[Document],
    library: &Library,
    asked_words: &mut [Asked],
    exact: &HashSet<usize>,
) -> (Vec<(usize, f64)>, HashMap<String, f64>) {
    // Every word of the library is compared once, however often it was said,
    // and only of those close to a word of the query it is counted where.
    let mut close: Vec<Close> = Vec::new();
    let mut numbers: Vec<Option<usize>> = Vec::with_capacity(library.words.len());
    for word in &library.words {
        let to: Vec<f64> = asked_words.iter().map(|one| one.closeness(word)).collect();
        numbers.push(to.iter().any(|one| *one > 0.0).then(|| {
            close.push(Close { word, to, times: 0 });
            close.len() - 1
        }));
    }
    let mut lengths = vec![0usize; documents.len()];
    for (at, text) in library.texts().enumerate() {
        let mut here: Vec<usize> = Vec::new();
        lengths[at] = text.len();
        for number in text.iter().filter_map(|word| numbers[*word as usize]) {
            if close[number].times == 0 {
                here.push(number);
            }
            close[number].times += 1;
        }
        for (term, asked) in asked_words.iter_mut().enumerate() {
            let said = here
                .iter()
                .map(|one| (close[*one].to[term], close[*one].times));
            let said = said.filter(|(closeness, _)| *closeness > 0.0);
            let best = said.reduce(|best, one| if one > best { one } else { best });
            if let Some((closeness, times)) = best {
                asked.found.push((at, closeness, times));
            }
        }
        for number in here {
            close[number].times = 0;
        }
    }
    let count = documents.len() as f64;
    let average_length = (lengths.iter().sum::<usize>() as f64 / count).max(1.0);

    let mut weights: HashMap<String, f64> = HashMap::new();
    let mut scores: HashMap<usize, f64> = HashMap::new();
    let mut covered: HashMap<usize, f64> = HashMap::new();
    let mut asked = 0.0;
    for (term, one) in asked_words.iter().enumerate() {
        // A word that is nowhere in the library tells no text from another.
        if one.found.is_empty() {
            continue;
        }
        let holding = one.found.len() as f64;
        let rarity = (1.0 + (count - holding + 0.5) / (holding + 0.5)).ln();
        asked += rarity;
        for Close { word, to, .. } in close.iter().filter(|close| close.to[term] > 0.0) {
            let weight = weights.entry(word.to_string()).or_default();
            *weight = weight.max(rarity * to[term]);
        }
        for &(at, closeness, times) in &one.found {
            if exact.contains(&at) {
                continue;
            }
            let times = times as f64;
            let length = lengths[at] as f64 / average_length;
            let slowing = SATURATION * (1.0 - LENGTH_WEIGHT + LENGTH_WEIGHT * length);
            *scores.entry(at).or_default() +=
                rarity * closeness * times * (SATURATION + 1.0) / (times + slowing);
            *covered.entry(at).or_default() += rarity * closeness;
        }
    }
    let mut found: Vec<(usize, f64)> = scores
        .into_iter()
        .filter(|(at, _)| covered[at] >= COVERAGE * asked)
        .collect();
    closest_first(documents, &mut found);
    found.truncate(RELATED);
    let found = found.into_iter().map(|(at, _)| (at, covered[&at] / asked));
    (found.collect(), weights)
}

/// What to listen for: every word of the query, and every two neighbours read
/// as one, for a name that was typed or written as two words.
fn names(terms: &[String], asked: &[Asked], is_there: bool) -> Vec<Name> {
    let place = |term: &String| asked.iter().position(|one| one.term == *term);
    let alone = (0..asked.len()).map(|term| vec![term]);
    let pairs = terms.windows(2).map(|two| two.iter().filter_map(place));
    alone
        .chain(pairs.map(Iterator::collect))
        .filter_map(|terms| {
            let words: Vec<&str> = terms.iter().map(|at| asked[*at].term.as_str()).collect();
            Name::new(terms, &words, is_there)
        })
        .take(64)
        .collect()
}

/// The texts in which a part of the query sounds and the rest of it is said,
/// each with how close it is, the closest first.
fn misheard(
    documents: &[Document],
    library: &Library,
    holding: &[u32],
    small: &HashSet<String>,
    asked: &[Asked],
    names: &[Name],
    exact: &HashSet<usize>,
) -> Vec<usize> {
    if names.is_empty() {
        return Vec::new();
    }
    let words = Words::read(library.words.clone(), names, |word| small.contains(word));
    let mut found: Vec<(usize, f64)> = Vec::new();
    let mut closest = vec![0.0; asked.len()];
    for (at, text) in library.texts().enumerate() {
        closest.fill(0.0);
        for from in 0..text.len() {
            words.heard(&text[from..], |name, closeness, long| {
                let said = text[from..from + long].iter();
                let texts = said.map(|word| holding[*word as usize]).min();
                let closeness = closeness - COMMON * f64::from(texts.unwrap_or(1).ilog2());
                for term in &name.terms {
                    closest[*term] = closeness.max(closest[*term]);
                }
            });
        }
        if exact.contains(&at) || closest.iter().all(|one| *one == 0.0) {
            continue;
        }
        for (one, closest) in asked.iter().zip(&mut closest) {
            if let Ok(place) = one.found.binary_search_by_key(&at, |(at, ..)| *at) {
                *closest = one.found[place].1.max(*closest);
            }
        }
        if closest.iter().all(|one| *one > 0.0) {
            found.push((at, closest.iter().sum::<f64>() / asked.len() as f64));
        }
    }
    closest_first(documents, &mut found);
    found.truncate(MISHEARD);
    found.into_iter().map(|(at, _)| at).collect()
}

fn closest_first(documents: &[Document], found: &mut [(usize, f64)]) {
    // Scores that differ by a rounding are the same score.
    let rounded = |score: f64| (score * 1e9).round();
    found.sort_by(|(one, score), (two, other)| {
        rounded(*other)
            .total_cmp(&rounded(*score))
            .then_with(|| newer_first(&documents[*one], &documents[*two]))
    });
}

/// What is spelled like the query comes first, then what sounds like it, then
/// what only shares some of its letters.
fn together(spelled: Vec<(usize, f64)>, misheard: Vec<usize>) -> Vec<usize> {
    let alike = |alike: bool| {
        let spelled = spelled.iter();
        let spelled = spelled.filter(move |(_, share)| (*share >= SPELLED_ALIKE) == alike);
        spelled.map(|(at, _)| *at)
    };
    let mut all: Vec<usize> = Vec::new();
    for at in alike(true).chain(misheard).chain(alike(false)) {
        if !all.contains(&at) {
            all.push(at);
        }
    }
    all.truncate(RELATED);
    all
}

/// What in a text says something about the query.
pub(crate) struct Clues {
    /// How much each word of the library says, by its spelling.
    weights: HashMap<String, f64>,
    names: Vec<Name>,
    small: HashSet<String>,
}

impl Clues {
    /// How much each of these words says. A word that sounds like a name says
    /// more than any that shares its letters.
    pub(crate) fn weigh(&self, words: &[(String, Range<usize>)]) -> Vec<f64> {
        let texts: Vec<&str> = words.iter().map(|(word, _)| word.as_str()).collect();
        let weight = |word: &&str| self.weights.get(*word).copied().unwrap_or(0.0);
        let mut weights: Vec<f64> = texts.iter().map(weight).collect();
        let sounds = Words::read(texts, &self.names, |word| self.small.contains(word));
        let numbers: Vec<u32> = (0..words.len() as u32).collect();
        let mut heard: Vec<(Vec<usize>, f64, Range<usize>)> = Vec::new();
        for from in 0..words.len() {
            sounds.heard(&numbers[from..], |name, closeness, long| {
                heard.push((name.terms.clone(), closeness, from..from + long));
            });
        }
        for (name, closeness, place) in &heard {
            // Beside "кубернетис" also "на кубернетис" sounds like the name.
            let has_closer = heard.iter().any(|(other, closer, at)| {
                other == name && closer > closeness && at.start < place.end && place.start < at.end
            });
            if !has_closer {
                for weight in &mut weights[place.clone()] {
                    *weight = weight.max(100.0 * closeness);
                }
            }
        }
        weights
    }
}

/// A word of the library that is close to one of the query.
struct Close<'a> {
    word: &'a str,
    /// How close to each word of the query. Zero is not close.
    to: Vec<f64>,
    /// How often the text that is being read says it.
    times: usize,
}

/// A word of the query.
struct Asked {
    term: String,
    /// None for a short word: it is only ever itself, half of three letters
    /// says nothing.
    pieces: Option<Vec<[char; 3]>>,
    /// The texts that say it or something close: which one, how close, and how
    /// often.
    found: Vec<(usize, f64, usize)>,
}

impl Asked {
    fn new(term: String) -> Self {
        Self {
            pieces: pieces(&term),
            found: Vec::new(),
            term,
        }
    }

    /// Whether `word` is this one, holds it, or is spelled close to it.
    fn closeness(&self, word: &str) -> f64 {
        #[cfg(test)]
        tests::COMPARED.with(|compared| compared.set(compared.get() + 1));
        if word == self.term {
            return 1.0;
        }
        let (Some(asked), Some(said)) = (&self.pieces, pieces(word)) else {
            return 0.0;
        };
        let shared = said.iter().filter(|piece| asked.contains(piece)).count();
        let alike = 2.0 * shared as f64 / (asked.len() + said.len()) as f64;
        if word.contains(self.term.as_str()) {
            alike.max(0.9)
        } else if alike >= CLOSENESS {
            alike
        } else {
            0.0
        }
    }
}

/// Every three neighbouring letters, each once, of a word of four or more.
fn pieces(word: &str) -> Option<Vec<[char; 3]>> {
    let letters: Vec<char> = word.chars().collect();
    if letters.len() < 4 {
        return None;
    }
    let mut pieces: Vec<[char; 3]> = letters
        .windows(3)
        .map(|piece| [piece[0], piece[1], piece[2]])
        .collect();
    pieces.sort_unstable();
    pieces.dedup();
    Some(pieces)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Hit, Span};
    use std::cell::Cell;

    thread_local! {
        /// How many times a word of the library was compared with one of the
        /// query.
        pub(super) static COMPARED: Cell<usize> = const { Cell::new(0) };
    }

    fn said(id: &str, at: i64, text: &str) -> Document {
        Document {
            id: id.into(),
            created_at_ms: at,
            text: text.into(),
            ..Document::default()
        }
    }

    fn ids(hits: &[Hit]) -> Vec<&str> {
        hits.iter().map(|hit| hit.id.as_str()).collect()
    }

    fn marked(hit: &Hit) -> Vec<String> {
        let units: Vec<u16> = hit.snippet.encode_utf16().collect();
        hit.matches
            .iter()
            .map(|(from, to)| String::from_utf16(&units[*from..*to]).unwrap())
            .collect()
    }

    /// Words said `every` milliseconds, the first at `from`.
    fn spoken(text: &str, every: u64, from: u64) -> Vec<Span> {
        text.split(' ')
            .enumerate()
            .map(|(at, word)| Span {
                text: word.into(),
                start_ms: from + at as u64 * every,
            })
            .collect()
    }

    #[test]
    fn a_word_is_compared_once_however_often_it_was_said() {
        let library: Vec<Document> = (0..3_000)
            .map(|at| {
                said(
                    &at.to_string(),
                    at,
                    "Ask Elena about the lease, Elena knows",
                )
            })
            .collect();
        find(&library, "Ellena leases");
        assert_eq!(COMPARED.take(), 2 * 6);
    }

    // What holds every word.

    #[test]
    fn exact_comes_first_newest_first_and_related_follows() {
        let library = [
            said("old", 1, "The lease ends in June."),
            said("other", 2, "Elena is on holiday."),
            said("new", 3, "Ask Elena about the lease."),
        ];
        assert_eq!(ids(&find(&library, "lease").exact), ["new", "old"]);
        let found = find(&library, "elena lease");
        assert_eq!(ids(&found.exact), ["new"], "every word, in any order");
        let mut related = ids(&found.related);
        related.sort_unstable();
        assert_eq!(related, ["old", "other"]);
    }

    #[test]
    fn capitals_accents_and_parts_of_words_do_not_matter() {
        let library = [
            said("zurich", 1, "Die Überweisung nach Zürich wurde bestätigt."),
            said("name", 2, "OpenRamble is ready."),
        ];
        assert_eq!(ids(&find(&library, "uberweisung ZURICH").exact), ["zurich"]);
        assert_eq!(ids(&find(&library, "ramble").exact), ["name"]);
        assert_eq!(marked(&find(&library, "zurich").exact[0]), ["Zürich"]);
    }

    #[test]
    fn a_recording_is_found_by_its_name_and_by_its_whole_transcript() {
        let long = ["and then we talked about other things."; 400].join(" ");
        let mut recording = said("r", 1, &format!("{long} The budget is forty thousand."));
        recording.title = "Architecture review".into();
        let library = [recording];
        assert_eq!(ids(&find(&library, "forty thousand").exact), ["r"]);
        assert_eq!(ids(&find(&library, "architecture budget").exact), ["r"]);
        let by_name = &find(&library, "architecture").exact[0];
        assert!(by_name.snippet.starts_with("and then we talked"));
        assert!(by_name.matches.is_empty());
        assert_eq!(by_name.start_ms, None);
    }

    #[test]
    fn nothing_typed_finds_nothing() {
        let library = [said("a", 1, "Anything at all.")];
        assert_eq!(find(&library, ""), Found::default());
        assert_eq!(find(&library, "  \n "), Found::default());
        assert_eq!(find(&[], "anything"), Found::default());
    }

    // Words that say nothing.

    fn terms(query: &str) -> Vec<&str> {
        search_terms(query).0
    }

    #[test]
    fn the_words_of_a_question_are_ignored() {
        assert_eq!(
            terms("What did we decide about the lease?"),
            ["decide", "lease"]
        );
        assert_eq!(terms("что мы говорили про договор"), ["договор"]);
        assert_eq!(terms("co powiedział był mówiła kontrakt"), ["kontrakt"]);
        assert_eq!(terms("Was haben wir über den Vertrag gesagt"), ["Vertrag"]);
        assert_eq!(terms("מה אמרנו על החוזה"), ["החוזה"]);
        assert_eq!(terms("τι είπαμε για το συμβόλαιο"), ["συμβόλαιο"]);
    }

    #[test]
    fn the_marks_of_a_sentence_are_not_searched_for() {
        assert_eq!(terms("«lease», (rent)"), ["lease", "rent"]);
        assert_eq!(terms("C++ or C#"), ["C++", "C#"]);
        assert_eq!(terms("?"), ["?"]);
        let library = [said("a", 1, "The lease ends in June.")];
        assert_eq!(
            ids(&find(&library, "When does the lease end?").exact),
            ["a"]
        );
    }

    #[test]
    fn a_word_is_ignored_only_in_its_own_language() {
        assert_eq!(terms("the war in the north"), ["war", "north"]);
        assert_eq!(terms("our son and the car"), ["son", "car"]);
        assert_eq!(terms("на back"), ["back"]);
        assert_eq!(terms("on на back"), ["on", "на", "back"]);
    }

    #[test]
    fn a_search_for_nothing_but_such_words_still_searches_for_them() {
        assert_eq!(terms("where"), ["where"]);
        let library = [
            said("be", 1, "To be or not to be."),
            said("b", 2, "Ship it."),
        ];
        assert_eq!(ids(&find(&library, "to be").exact), ["be"]);
    }

    #[test]
    fn every_language_of_the_app_has_a_list() {
        let mut languages: Vec<&str> = stop_words::lists().iter().map(|(code, _)| *code).collect();
        languages.sort_unstable();
        let expected =
            "bg cs da de el en es et fi fr he hr hu it lt lv mt nl pl pt ro ru sk sl sv uk";
        assert_eq!(languages.join(" "), expected);
        assert!(stop_words::lists().iter().all(|(_, list)| list.len() > 40));
    }

    // What says something close to it.

    #[test]
    fn another_ending_and_a_slip_of_the_finger_are_related() {
        let library = [
            said(
                "contract",
                1,
                "Нужно согласовать договор по деплою новой версии.",
            ),
            said(
                "cluster",
                2,
                "We decided to move the Kubernetes cluster on Monday.",
            ),
            said("other", 3, "Buy lemons and bread."),
        ];
        assert_eq!(ids(&find(&library, "договорами").related), ["contract"]);
        let slip = find(&library, "Kuberntes");
        assert_eq!(ids(&slip.related), ["cluster"]);
        assert_eq!(marked(&slip.related[0]), ["Kubernetes"]);
    }

    #[test]
    fn one_common_word_out_of_many_is_not_an_answer() {
        let mut library: Vec<Document> = (0..40)
            .map(|at| {
                said(
                    &at.to_string(),
                    at,
                    &format!("Meeting number {at} went fine."),
                )
            })
            .collect();
        library.push(said("answer", 50, "Elena signed the insurance contract."));
        let found = find(&library, "Elena insurance contract meeting");
        assert!(found.exact.is_empty());
        assert_eq!(ids(&found.related), ["answer"]);
    }

    #[test]
    fn related_shows_the_sentence_that_says_the_most() {
        let library = [said(
            "a",
            1,
            "The contract is long. Then lunch. Elena read the contract twice. The end.",
        )];
        let found = find(&library, "Elena contract Friday");
        let passage = &found.related[0];
        assert!(passage
            .snippet
            .starts_with("Elena read the contract twice."));
        assert_eq!(marked(passage), ["Elena", "contract"]);
    }

    #[test]
    fn related_stops_at_its_limit() {
        let library: Vec<Document> = (0..30)
            .map(|at| said(&at.to_string(), at, &format!("Elena called, take {at}.")))
            .collect();
        assert_eq!(find(&library, "elena friday").related.len(), RELATED);
    }

    // The place that is shown.

    // What only sounds like it. More cases are in core/conformance.

    #[test]
    fn a_misheard_name_is_found_by_its_own_spelling() {
        let library = [
            said("vault", 1, "We keep the secrets in open bowel now."),
            said("cluster", 2, "Перенеси кластер на кубернетис до пятницы."),
            said("other", 3, "Buy lemons and bread."),
        ];
        let vault = find(&library, "OpenBao");
        assert!(vault.exact.is_empty());
        assert_eq!(ids(&vault.related), ["vault"]);
        assert_eq!(marked(&vault.related[0]), ["open", "bowel"]);
        let cluster = find(&library, "Kubernetes");
        assert_eq!(ids(&cluster.related), ["cluster"]);
        assert_eq!(marked(&cluster.related[0]), ["кубернетис"]);
    }

    #[test]
    fn at_most_three_only_sound_like_it() {
        let library: Vec<Document> = (0..9)
            .map(|at| {
                let text = format!("Перенеси кластер {at} на кубернетис.");
                said(&at.to_string(), at, &text)
            })
            .collect();
        assert_eq!(ids(&find(&library, "Kubernetes").related), ["8", "7", "6"]);
    }

    #[test]
    fn what_is_spelled_alike_comes_before_what_sounds_alike() {
        let library = [
            said("spelled", 1, "The Kubernets cluster is up."),
            said("heard", 2, "Перенеси кластер на кубернетис."),
        ];
        let found = find(&library, "Kubernetes");
        assert_eq!(ids(&found.related), ["spelled", "heard"]);
    }

    #[test]
    fn a_long_text_is_shown_around_the_first_match() {
        let (before, after) = (["word"; 40].join(" "), ["more"; 80].join(" "));
        let library = [said(
            "a",
            1,
            &format!("{before} the needle is here {after}"),
        )];
        let passage = &find(&library, "needle").exact[0];
        assert!(passage.snippet.starts_with("…word "), "{}", passage.snippet);
        assert!(passage.snippet.ends_with('…'), "{}", passage.snippet);
        assert!(passage.snippet.chars().count() < 220);
        assert_eq!(marked(passage), ["needle"]);
    }

    #[test]
    fn a_short_text_is_shown_whole() {
        let library = [said("a", 1, "We ship on Friday.\n\nThen we rest.")];
        let snippet = &find(&library, "ship").exact[0].snippet;
        assert_eq!(snippet, "We ship on Friday. Then we rest.", "no dots");
    }

    #[test]
    fn every_place_a_word_is_found_is_marked_once() {
        let library = [said("a", 1, "🌊 Go to town tomorrow, to the market.")];
        let found = find(&library, "to tomorrow town");
        assert_eq!(marked(&found.exact[0]), ["town", "tomorrow"]);
    }

    // When it was said.

    #[test]
    fn the_time_is_the_one_the_word_was_said_at() {
        let text = "We met on Monday and again on Tuesday then Monday was over";
        let mut take = said("a", 1, text);
        take.spans = spoken(text, 2_000, 10_000);
        let library = [take];
        let start = |query| find(&library, query).exact[0].start_ms;
        assert_eq!(start("monday"), Some(16_000));
        assert_eq!(start("tuesday"), Some(24_000));
        let related = &find(&library, "tuesdays").related[0];
        assert_eq!(related.start_ms, Some(24_000));
    }

    #[test]
    fn a_line_of_a_transcript_gives_its_own_start() {
        let lines = [
            "Hello everyone.",
            "The release is on Tuesday, a big release.",
        ];
        let mut recording = said("a", 1, &lines.join(" "));
        recording.spans = [0, 42_000]
            .into_iter()
            .zip(lines)
            .map(|(start_ms, text)| Span {
                text: text.into(),
                start_ms,
            })
            .collect();
        assert_eq!(
            find(&[recording], "release").exact[0].start_ms,
            Some(42_000)
        );
    }

    #[test]
    fn no_time_is_invented() {
        let unknown = [said("a", 1, "The release is on Tuesday.")];
        assert_eq!(find(&unknown, "release").exact[0].start_ms, None);
        let mut changed = said("b", 1, "The release, yes the release, is on Friday.");
        changed.spans = spoken("The release is on Tuesday", 1_000, 0);
        let changed = [changed];
        assert_eq!(find(&changed, "release").exact[0].start_ms, None);
        assert_eq!(find(&changed, "friday").exact[0].start_ms, None);
    }

    #[test]
    fn documents_and_results_travel_as_json() {
        let documents =
            r#"[{"id": "a", "created_at_ms": 10, "text": "The budget is ten thousand."}]"#;
        let found = crate::find_json(documents, "budget").unwrap();
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&found).unwrap(),
            serde_json::json!({
                "exact": [{
                    "id": "a",
                    "snippet": "The budget is ten thousand.",
                    "matches": [[4, 10]],
                    "startMs": null,
                }],
                "related": [],
            })
        );
    }
}
