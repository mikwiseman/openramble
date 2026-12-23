//! Cuts a word into the pieces that the net knows: BERT's WordPiece. The
//! longest known beginning is one piece, then the longest known part of what is
//! left, which the list writes with "##" in front.

/// A longer word is not cut, it is unknown. BERT's own number.
const LONGEST: usize = 100;

pub struct Pieces<'a> {
    /// Sorted by their bytes. The place in the list is the number of a piece.
    list: Vec<&'a str>,
    lower: bool,
    pub start: u32,
    pub end: u32,
    unknown: u32,
}

impl<'a> Pieces<'a> {
    /// None when the list is not sorted or lacks one of BERT's own words.
    pub fn new(list: Vec<&'a str>, lower: bool) -> Option<Self> {
        if !list.is_sorted() {
            return None;
        }
        Some(Pieces {
            start: find(&list, "[CLS]")?,
            end: find(&list, "[SEP]")?,
            unknown: find(&list, "[UNK]")?,
            list,
            lower,
        })
    }

    pub fn of(&self, word: &str) -> Vec<u32> {
        let mut pieces = Vec::new();
        for part in split(&self.written(word)) {
            self.cut(&part, &mut pieces);
        }
        pieces
    }

    /// The word in the letters of the list.
    fn written(&self, word: &str) -> String {
        let word = word.replace('’', "'");
        if !self.lower {
            return word;
        }
        word.chars()
            .filter(|sign| !matches!(sign, '\u{300}'..='\u{36F}'))
            .map(without_accent)
            .flat_map(char::to_lowercase)
            .collect()
    }

    fn cut(&self, part: &str, pieces: &mut Vec<u32>) {
        let before = pieces.len();
        let mut rest = part.to_owned();
        while !rest.is_empty() && part.chars().count() <= LONGEST {
            let shortest = if pieces.len() == before { 0 } else { 2 };
            let known = rest
                .char_indices()
                .map(|(at, sign)| at + sign.len_utf8())
                .rev()
                .take_while(|&end| end > shortest)
                .find_map(|end| Some((end, find(&self.list, &rest[..end])?)));
            let Some((end, piece)) = known else { break };
            pieces.push(piece);
            rest.replace_range(..end, "##");
            if rest == "##" {
                return;
            }
        }
        // One unknown part makes the whole word unknown.
        pieces.truncate(before);
        pieces.push(self.unknown);
    }
}

fn find(list: &[&str], piece: &str) -> Option<u32> {
    list.binary_search(&piece).ok().map(|at| at as u32)
}

/// "it's" is three parts: the signs inside a word stand alone here.
fn split(word: &str) -> Vec<String> {
    let mut parts = vec![String::new()];
    for sign in word.chars() {
        if sign.is_ascii_punctuation() {
            parts.extend([sign.to_string(), String::new()]);
        } else if let Some(last) = parts.last_mut() {
            last.push(sign);
        }
    }
    parts.retain(|part| !part.is_empty());
    parts
}

/// "José" is "jose" for a model of small letters. The Latin letters of
/// Europe and Vietnam are here, and the two Cyrillic ones that Unicode takes
/// apart. An accent written as a sign of its own is dropped before.
fn without_accent(letter: char) -> char {
    match letter {
        'À'..='Å' | 'à'..='å' | 'Ā'..='ą' | 'Ạ'..='ặ' => 'a',
        'Ç' | 'ç' | 'Ć'..='č' => 'c',
        'Ď' | 'ď' => 'd',
        'È'..='Ë' | 'è'..='ë' | 'Ē'..='ě' | 'Ẹ'..='ệ' => 'e',
        'Ĝ'..='ģ' => 'g',
        'Ĥ' | 'ĥ' => 'h',
        'Ì'..='Ï' | 'ì'..='ï' | 'Ĩ'..='İ' | 'Ỉ'..='ị' => 'i',
        'Ĵ' | 'ĵ' => 'j',
        'Ķ' | 'ķ' => 'k',
        'Ĺ'..='ľ' => 'l',
        'Ñ' | 'ñ' | 'Ń'..='ň' => 'n',
        'Ò'..='Ö' | 'ò'..='ö' | 'Ō'..='ő' | 'Ơ' | 'ơ' | 'Ọ'..='ợ' => 'o',
        'Ŕ'..='ř' => 'r',
        'Ś'..='š' | 'Ș' | 'ș' => 's',
        'Ţ'..='ť' | 'Ț' | 'ț' => 't',
        'Ù'..='Ü' | 'ù'..='ü' | 'Ũ'..='ų' | 'Ư' | 'ư' | 'Ụ'..='ự' => 'u',
        'Ŵ' | 'ŵ' => 'w',
        'Ý' | 'ý' | 'ÿ' | 'Ŷ'..='Ÿ' | 'Ỳ'..='ỹ' => 'y',
        'Ź'..='ž' => 'z',
        'Й' | 'й' => 'и',
        'Ё' | 'ё' => 'е',
        _ => letter,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cut(lower: bool, word: &str) -> Vec<&'static str> {
        let mut list = vec![
            "[CLS]", "[SEP]", "[UNK]", "'", "-", "it", "s", "un", "##want", "##ed", "wanted",
            "jose", "##h", "Аня", "Ан", "##е", "##", "#",
        ];
        list.sort_unstable();
        let pieces = Pieces::new(list.clone(), lower).unwrap();
        pieces
            .of(word)
            .iter()
            .map(|&at| list[at as usize])
            .collect()
    }

    #[test]
    fn the_longest_known_beginning_first() {
        assert_eq!(cut(true, "unwanted"), ["un", "##want", "##ed"]);
        assert_eq!(cut(true, "wanted"), ["wanted"]);
        assert_eq!(cut(false, "Ане"), ["Ан", "##е"]);
    }

    #[test]
    fn one_unknown_part_makes_a_word_unknown() {
        assert_eq!(cut(true, "unwantedly"), ["[UNK]"]);
        assert_eq!(cut(true, &"un".repeat(51)), ["[UNK]"]);
        assert_eq!(cut(true, "€"), ["[UNK]"]);
        assert_eq!(cut(true, "it-€"), ["it", "-", "[UNK]"]);
    }

    #[test]
    fn signs_inside_a_word_stand_alone() {
        assert_eq!(cut(true, "It’s"), ["it", "'", "s"]);
        assert_eq!(cut(true, "un-"), ["un", "-"]);
    }

    #[test]
    fn small_letters_without_accents_only_where_the_model_wants_them() {
        assert_eq!(cut(true, "JOSÉ"), ["jose"]);
        assert_eq!(cut(true, "Jose\u{301}h"), ["jose", "##h"]);
        assert_eq!(cut(false, "José"), ["[UNK]"]);
        assert_eq!(cut(true, "\u{301}"), [""; 0]);
    }

    #[test]
    fn a_list_that_is_not_sorted_is_refused() {
        assert!(Pieces::new(vec!["[SEP]", "[CLS]", "[UNK]"], true).is_none());
        assert!(Pieces::new(vec!["[CLS]", "[SEP]"], true).is_none());
    }
}
