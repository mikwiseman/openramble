//! How words sound, the same in Latin and in Cyrillic letters, so that a name
//! is found by its own spelling where it was written the way it was heard.
//!
//! No model and no list of names. A word is read letter by letter by the rules
//! in `recall-sounds.tsv`, which every platform reads, and two rows of sounds
//! are compared like two spellings, except that a slip has its price: "t" for
//! "d" costs next to nothing, a vowel little, "k" for "m" makes another word.

use std::sync::OnceLock;

use ramble_text::heard_names::is_ordinary;

/// Three kinds of lines. `skip`: what it costs to leave these sounds out.
/// `swap`: what it costs to take one of the two for the other. `read`: which
/// sounds these letters make, `^` at the start of a word, `$` at its end, the
/// most letters first. `name`: what a letter is called.
const RULES: &str = include_str!(
    "../../../Packages/DictationCore/Sources/DictationCore/Resources/recall-sounds.tsv"
);

/// Every sound of the file. A sound is its place in here.
const SOUNDS: &str = "aeiouwptkfsSbdgvzJCThmnlr";
const COUNT: usize = SOUNDS.len();
/// Two sounds that nobody takes for each other.
const FAR: u16 = 100;
/// So many consonants and nothing else are read by the names of the letters:
/// "GPT", "SQL".
const SPELLED: usize = 5;
/// The longest word that is read, in letters.
const LONGEST_WORD: usize = 48;

struct Rule {
    letters: Vec<char>,
    at_start: bool,
    at_end: bool,
    sounds: Vec<u8>,
}

struct Table {
    skip: [u16; COUNT],
    swap: [[u16; COUNT]; COUNT],
    /// By the first letter, the most letters first.
    rules: Vec<Vec<Rule>>,
    names: Vec<(char, Vec<u8>)>,
}

fn number(sound: char) -> u8 {
    SOUNDS.find(sound).expect("a sound") as u8
}

fn table() -> &'static Table {
    static TABLE: OnceLock<Table> = OnceLock::new();
    TABLE.get_or_init(|| {
        let mut table = Table {
            skip: [0; COUNT],
            swap: [[FAR; COUNT]; COUNT],
            rules: Vec::new(),
            names: Vec::new(),
        };
        (0..COUNT).for_each(|sound| table.swap[sound][sound] = 0);
        for line in RULES.lines() {
            let mut fields = line.split('\t');
            let mut field = || fields.next().expect("three fields");
            let (kind, what, value) = (field(), field(), field());
            let price = || value.parse().expect("a price");
            let sounds = || value.chars().map(number).collect();
            match kind {
                "skip" => what
                    .chars()
                    .for_each(|sound| table.skip[usize::from(number(sound))] = price()),
                "swap" => {
                    for pair in what.split(' ') {
                        let pair: Vec<usize> = pair.chars().map(|s| number(s).into()).collect();
                        table.swap[pair[0]][pair[1]] = price();
                        table.swap[pair[1]][pair[0]] = price();
                    }
                }
                "name" => table
                    .names
                    .extend(what.chars().map(|letter| (letter, sounds()))),
                _ => {
                    let letters: Vec<char> = what.trim_matches(['^', '$']).chars().collect();
                    let first = letters[0] as usize;
                    if table.rules.len() <= first {
                        table.rules.resize_with(first + 1, Vec::new);
                    }
                    table.rules[first].push(Rule {
                        letters,
                        at_start: what.starts_with('^'),
                        at_end: what.ends_with('$'),
                        sounds: sounds(),
                    });
                }
            }
        }
        for rules in &mut table.rules {
            rules.sort_by_key(|rule| std::cmp::Reverse(rule.letters.len()));
        }
        table
    })
}

/// Adds the sounds of a folded word, the same one never twice in a row. A word
/// with a letter that no rule reads has none.
fn read(word: &str, into: &mut Vec<u8>) {
    let table = table();
    let mut letters = [' '; LONGEST_WORD];
    let mut count = 0;
    for letter in word.chars() {
        if count == LONGEST_WORD {
            return;
        }
        letters[count] = letter;
        count += 1;
    }
    let letters = &letters[..count];
    let from = into.len();
    let name = |letter: &char| table.names.iter().find(|(one, _)| one == letter);
    // An "s" alone is the end of a word: "Reddy's".
    let is_spelled = letters.len() <= SPELLED && letters != ['s'];
    if is_spelled && letters.iter().all(|letter| name(letter).is_some()) {
        let names = letters.iter().filter_map(name);
        return names.for_each(|(_, sounds)| into.extend(sounds));
    }
    let mut at = 0;
    while at < letters.len() {
        let rules = table.rules.get(letters[at] as usize);
        let rule = rules.into_iter().flatten().find(|rule| {
            letters[at..].starts_with(&rule.letters)
                && (!rule.at_start || at == 0)
                && (!rule.at_end || at + rule.letters.len() == letters.len())
        });
        let Some(rule) = rule else {
            return into.truncate(from);
        };
        for sound in &rule.sounds {
            if into[from..].last() != Some(sound) {
                into.push(*sound);
            }
        }
        at += rule.letters.len();
    }
}

/// The most sounds of a name.
const MOST: usize = 32;
/// Names that weigh less mean nothing by their sound alone.
const LIGHTEST: u16 = 24;
/// How many words of a text a name can be spread over.
const LONGEST: usize = 3;

/// The price of what was heard so far against every beginning of a name.
type Row = [u16; MOST + 1];

/// One thing to listen for: a word of the query, or two neighbours as one.
pub(crate) struct Name {
    /// Which words of the query.
    pub(crate) terms: Vec<usize>,
    /// What it costs to leave each of its sounds out.
    skips: Vec<u16>,
    /// What it costs to hear a sound in the place of each of its own.
    swaps: [[u16; MOST]; COUNT],
    /// What it costs to hear nothing of it.
    weight: u16,
    /// The most that may be different.
    limit: u16,
    /// The same where all that was heard are ordinary words. They mostly are
    /// what was said.
    strict: u16,
}

impl Name {
    /// `is_there`: the library has the words as they were typed, or nearly, so
    /// that only what sounds the same is worth showing beside them.
    pub(crate) fn new(terms: Vec<usize>, words: &[&str], is_there: bool) -> Option<Self> {
        let table = table();
        let weigh = |sounds: &[u8]| -> Vec<u16> {
            let skips = sounds.iter().map(|sound| table.skip[usize::from(*sound)]);
            skips.collect()
        };
        let mut sounds = Vec::new();
        let mut lightest = u16::MAX;
        for word in words {
            let before = sounds.len();
            read(word, &mut sounds);
            if sounds.len() == before {
                return None;
            }
            lightest = lightest.min(weigh(&sounds[before..]).iter().sum());
        }
        let skips = weigh(&sounds);
        let weight: u16 = skips.iter().sum();
        if sounds.len() > MOST || weight < LIGHTEST {
            return None;
        }
        let mut swaps = [[FAR; MOST]; COUNT];
        for (swaps, prices) in swaps.iter_mut().zip(&table.swap) {
            for (swap, sound) in swaps.iter_mut().zip(&sounds) {
                *swap = prices[usize::from(*sound)];
            }
        }
        let is_doubtful = is_there || words.iter().all(|word| is_ordinary(word));
        let mut limit = (weight - 22) / if is_doubtful { 5 } else { 2 };
        if words.len() > 1 {
            // One of two words must not be missing altogether.
            limit = limit.min(lightest / 2);
        }
        Some(Self {
            terms,
            skips,
            swaps,
            weight,
            limit: limit.max(2),
            strict: (limit * 3 / 5).max(2),
        })
    }

    /// Nothing heard yet.
    fn silence(&self) -> Row {
        let mut row = [0; MOST + 1];
        for (at, skip) in self.skips.iter().enumerate() {
            row[at + 1] = row[at] + skip;
        }
        row
    }

    /// Hears one word more.
    fn hear(&self, row: &mut Row, word: &[u8]) {
        let skip = &table().skip;
        for sound in word {
            let left_out = skip[usize::from(*sound)];
            let swaps = &self.swaps[usize::from(*sound)];
            let mut before = row[0];
            let mut last = before + left_out;
            row[0] = last;
            for ((price, skip), swap) in row[1..].iter_mut().zip(&self.skips).zip(swaps) {
                last = (before + swap).min(*price + left_out).min(last + skip);
                before = std::mem::replace(price, last);
            }
        }
    }

    /// What it costs that all of this was heard and nothing else.
    fn price(&self, row: &Row) -> u16 {
        row[self.skips.len()]
    }

    /// The least that some beginning of it costs: more words only add to it.
    fn least(&self, row: &Row) -> u16 {
        let beginnings = row[1..=self.skips.len()].iter();
        beginnings.copied().min().unwrap_or(FAR)
    }
}

/// How the words of a library sound, for the names that are listened for.
pub(crate) struct Words<'a> {
    names: &'a [Name],
    words: Vec<&'a str>,
    sounds: Vec<u8>,
    ends: Vec<usize>,
    /// Which names a stretch that begins with this word may be, a bit each.
    begins: Vec<u64>,
    is_small: Vec<bool>,
}

impl<'a> Words<'a> {
    /// `is_small`: whether sentences are built with this word. Beside such
    /// words nearly everything sounds like something, so there only the very
    /// same sounds count.
    pub(crate) fn read(
        words: Vec<&'a str>,
        names: &'a [Name],
        is_small: impl Fn(&str) -> bool,
    ) -> Self {
        let mut all = Self {
            names,
            words,
            sounds: Vec::new(),
            ends: Vec::new(),
            begins: Vec::new(),
            is_small: Vec::new(),
        };
        for word in &all.words {
            let from = all.sounds.len();
            read(word, &mut all.sounds);
            let is_small = word.chars().nth(1).is_none() || is_small(word);
            let sounds = &all.sounds[from..];
            let may_begin = |name: &Name| {
                let mut row = name.silence();
                name.hear(&mut row, sounds);
                !sounds.is_empty() && name.least(&row) <= if is_small { 0 } else { name.limit }
            };
            let begins = names.iter().enumerate();
            let begins = begins.filter(|(_, name)| may_begin(name));
            all.begins
                .push(begins.fold(0, |all, (at, _)| all | 1 << at));
            all.ends.push(all.sounds.len());
            all.is_small.push(is_small);
        }
        all
    }

    fn sounds(&self, word: u32) -> &[u8] {
        let word = word as usize;
        let from = word.checked_sub(1).map_or(0, |before| self.ends[before]);
        &self.sounds[from..self.ends[word]]
    }

    /// For every name that the first of these words, or the first two or
    /// three together, sound like: which it is, how close, from 1 down, and
    /// how many words.
    pub(crate) fn heard(&self, text: &[u32], mut found: impl FnMut(&Name, f64, usize)) {
        let begins = self.begins[text[0] as usize];
        if begins == 0 {
            return;
        }
        for (at, name) in self.names.iter().enumerate() {
            if begins >> at & 1 == 0 {
                continue;
            }
            let mut row = name.silence();
            let mut limit = name.limit;
            let mut best: Option<(u16, usize)> = None;
            for (before, word) in text.iter().take(LONGEST).enumerate() {
                let sounds = self.sounds(*word);
                if sounds.is_empty() {
                    break;
                }
                name.hear(&mut row, sounds);
                // "Reddy's" is one word, whatever is in it.
                let is_ending = before > 0 && self.words[*word as usize] == "s";
                if self.is_small[*word as usize] && !is_ending {
                    limit = 0;
                }
                let price = name.price(&row);
                let is_name = || {
                    let mut said = text[..=before].iter();
                    !said.all(|word| is_ordinary(self.words[*word as usize]))
                };
                if price <= limit
                    && best.is_none_or(|(least, _)| price < least)
                    && (price <= name.strict || is_name())
                {
                    best = Some((price, before + 1));
                }
                if name.least(&row) > limit {
                    break;
                }
            }
            if let Some((price, words)) = best {
                found(name, 1.0 - f64::from(price) / f64::from(name.weight), words);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sounds(word: &str) -> String {
        let mut sounds = Vec::new();
        read(word, &mut sounds);
        let letters = SOUNDS.as_bytes();
        sounds
            .iter()
            .map(|sound| char::from(letters[usize::from(*sound)]))
            .collect()
    }

    #[test]
    fn both_alphabets_are_read_into_the_same_sounds() {
        assert_eq!(sounds("waiwai"), sounds("ваиваи"));
        assert_eq!(sounds("why"), sounds("ваи"));
        assert_eq!(sounds("nadia"), sounds("надя"));
        assert_eq!(sounds("nginx"), "enJinks");
        assert_eq!(sounds("grafana"), sounds("графана"));
    }

    #[test]
    fn consonants_alone_are_read_by_their_names() {
        assert_eq!(sounds("gpt"), sounds("джипити"));
        assert_eq!(sounds("mq"), sounds("эмкью"));
    }

    #[test]
    fn a_word_in_other_letters_has_no_sounds() {
        assert_eq!(sounds("שלום"), "");
        assert_eq!(sounds("5g"), "");
        assert_eq!(sounds(&"a".repeat(200)), "");
    }

    #[test]
    fn a_short_name_is_not_listened_for() {
        let heard = |word| Name::new(vec![0], &[word], false).is_some();
        assert!(heard("openbao"));
        assert!(!heard("ann"));
        assert!(!heard("5g"));
    }

    #[test]
    fn one_of_two_words_is_never_missing_altogether() {
        let two = Name::new(vec![0, 1], &["openbao", "lemons"], false).unwrap();
        let mut row = two.silence();
        for word in ["open", "bowel", "now"] {
            let mut sounds = Vec::new();
            read(word, &mut sounds);
            two.hear(&mut row, &sounds);
        }
        assert!(two.price(&row) > two.limit);
    }
}
