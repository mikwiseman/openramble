//! Independent law tests for second-ear joining and thinking-pause casing.
//!
//! The law: every word of the result stands, letter for letter, in one of the
//! two readings — allowing sentence-start case on a word whose other letters
//! are small, and our hyphen between words that the second text has side by
//! side. Number words may never join into a number that neither text has.

use ramble_text::pipeline::TextPipeline;
use ramble_text::second_ear::{
    keeping, keeps_only_known_words, respell, Language, Listener, Piece, TimedWord,
};
use ramble_text::thinking_pauses::{Pauses, Sound};
use ramble_text::TimedWordSpan;
use std::collections::{BTreeSet, HashSet};

fn timed(text: &str) -> Vec<TimedWord> {
    text.split_whitespace()
        .enumerate()
        .map(|(i, w)| TimedWord {
            text: w.to_string(),
            start: i as f64 * 0.4,
            end: i as f64 * 0.4 + 0.3,
        })
        .collect()
}

fn pieces(text: &str, certainties: &[f64]) -> Vec<Piece> {
    text.split_whitespace()
        .enumerate()
        .map(|(i, w)| Piece {
            text: format!("\u{2581}{w}"),
            certainty: certainties.get(i).copied().unwrap_or(0.5),
        })
        .collect()
}

fn join(
    a: &str,
    b: &str,
    language: Language,
    certainties: &[f64],
    in_pieces: bool,
    with_ear: bool,
) -> String {
    let words = timed(a);
    let ps = pieces(a, certainties);
    let score = |text: &str, _: i64, _: i64| -> Option<f32> {
        let mut h: u32 = 2_166_136_261;
        for byte in text.bytes() {
            h = (h ^ u32::from(byte)).wrapping_mul(16_777_619);
        }
        Some(-(((h >> 8) % 1000) as f32 / 1000.0))
    };
    let listener = Listener {
        score: &score,
        length: words.len() as i64 * 400 + 2_000,
    };
    respell(
        a,
        &words,
        &ps,
        b,
        language,
        &BTreeSet::new(),
        in_pieces,
        with_ear.then_some(&listener),
    )
    .text
}

/// Independent implementation of the law from PLAN.md (plus the hyphen rule).
fn law_strangers(text: &str, first: &str, second: &str) -> Vec<String> {
    fn cut(s: &str) -> Vec<(String, usize, usize)> {
        let mut raw = Vec::new();
        let (mut start, mut before) = (0, None);
        let mut it = s.char_indices().peekable();
        while let Some((idx, ch)) = it.next() {
            let after = it.peek().map(|&(_, c)| c);
            let split = match ch {
                '.' => {
                    !(before.is_some_and(char::is_alphanumeric)
                        && after.is_some_and(char::is_alphanumeric))
                }
                ',' | ':' => {
                    !(before.is_some_and(char::is_numeric) && after.is_some_and(char::is_numeric))
                }
                '!' | '?' | ';' | '…' | '–' | '—' | '―' | '"' | '«' | '»' | '‘' | '“' | '”'
                | '„' | '(' | ')' | '[' | ']' | '{' | '}' | '<' | '>' => true,
                c => c.is_whitespace(),
            };
            if split {
                raw.push((start, idx));
                start = idx + ch.len_utf8();
            }
            before = Some(ch);
        }
        raw.push((start, s.len()));
        let trim = ['\'', '’', '-', '\u{2011}', '*'];
        raw.into_iter()
            .filter_map(|(a, b)| {
                let slice = &s[a..b];
                let ls = slice.len() - slice.trim_start_matches(trim).len();
                let t = slice[ls..].trim_end_matches(trim);
                t.contains(char::is_alphanumeric)
                    .then(|| (t.to_string(), a + ls, a + ls + t.len()))
            })
            .collect()
    }
    fn twin(w: &str) -> Option<String> {
        let mut chars = w.chars();
        let first = chars.next()?;
        let rest = chars.as_str();
        if rest.contains(char::is_uppercase) {
            return None;
        }
        if first.is_uppercase() {
            Some(first.to_lowercase().chain(rest.chars()).collect())
        } else if first.is_lowercase() {
            Some(first.to_uppercase().chain(rest.chars()).collect())
        } else {
            None
        }
    }
    fn split_hyph(w: &str) -> Option<(Vec<&str>, Vec<char>)> {
        if !w.contains(['-', '\u{2011}']) {
            return None;
        }
        let (mut parts, mut hyphs, mut start) = (Vec::new(), Vec::new(), 0);
        for (i, c) in w.char_indices() {
            if matches!(c, '-' | '\u{2011}') {
                if i == start {
                    return None;
                }
                parts.push(&w[start..i]);
                hyphs.push(c);
                start = i + c.len_utf8();
            }
        }
        if start >= w.len() || hyphs.is_empty() {
            return None;
        }
        parts.push(&w[start..]);
        Some((parts, hyphs))
    }

    let fw = cut(first);
    let sw = cut(second);
    let mut known: HashSet<String> = HashSet::new();
    let mut f_left: HashSet<(String, char)> = HashSet::new();
    let mut f_right: HashSet<(char, String)> = HashSet::new();
    for (w, _, _) in &fw {
        known.insert(w.clone());
        if let Some((parts, hyphs)) = split_hyph(w) {
            for (i, &h) in hyphs.iter().enumerate() {
                f_left.insert((parts[i].to_string(), h));
                f_right.insert((h, parts[i + 1].to_string()));
            }
        }
    }
    let mut runs: Vec<Vec<String>> = Vec::new();
    let mut cur: Vec<String> = Vec::new();
    for (i, (w, s, _)) in sw.iter().enumerate() {
        known.insert(w.clone());
        if i > 0 {
            let gap = &second[sw[i - 1].2..*s];
            if gap.is_empty() || !gap.chars().all(char::is_whitespace) {
                if cur.len() >= 2 {
                    runs.push(std::mem::take(&mut cur));
                } else {
                    cur.clear();
                }
            }
        }
        cur.push(w.clone());
    }
    if cur.len() >= 2 {
        runs.push(cur);
    }

    cut(text)
        .into_iter()
        .map(|(w, _, _)| w)
        .filter(|w| {
            if known.contains(w) || twin(w).is_some_and(|t| known.contains(&t)) {
                return false;
            }
            if let Some((parts, hyphs)) = split_hyph(w) {
                let ours = hyphs.iter().enumerate().all(|(i, &h)| {
                    f_left.contains(&(parts[i].to_string(), h))
                        || (i == 0 && twin(parts[0]).is_some_and(|t| f_left.contains(&(t, h))))
                        || f_right.contains(&(h, parts[i + 1].to_string()))
                });
                let side_by_side = ours
                    && runs.iter().any(|run| {
                        run.windows(parts.len()).any(|win| {
                            (win[0] == parts[0] || twin(parts[0]).as_deref() == Some(&win[0]))
                                && win[1..].iter().zip(&parts[1..]).all(|(a, b)| a == b)
                        })
                    });
                if side_by_side {
                    return false;
                }
            }
            true
        })
        .collect()
}

#[test]
fn apostrophes_hyphens_capitals_and_marks_never_invent_a_word() {
    use Language::{English, Russian};
    for (lang, a, b, in_pieces, expected) in [
        // Apostrophes: straight and curly.
        (
            English,
            "I don't think so at all",
            "I do think so at all",
            true,
            "I don't think so at all",
        ),
        (
            English,
            "I'm going to the harbor now",
            "I am going to the harbor now",
            false,
            "I'm going to the harbor now",
        ),
        (
            English,
            "what\u{2019}s coming to the harbor now",
            "what is coming to the harbor now",
            false,
            "what\u{2019}s coming to the harbor now",
        ),
        // Capitals: iPhone never becomes IPhone at sentence start.
        (
            English,
            "Ifon is on the table now",
            "iPhone is on the table now",
            false,
            "iPhone is on the table now",
        ),
        // Hyphens: allowed when second has the words side by side, blocked otherwise.
        (
            Russian,
            "скажи по-руски, это",
            "скажи по русски это",
            false,
            "скажи по-русски, это",
        ),
        (
            English,
            "a saber-toothed tiger ran to the harber",
            "a saber tooth tiger ran to the harbor",
            false,
            "a saber-tooth tiger ran to the harbor",
        ),
        (
            English,
            "it was an all-right performance today",
            "it was an alright performance today",
            true,
            "it was an all-right performance today",
        ),
        (
            Russian,
            "мы всё-таки идем домой утром",
            "мы все токи идем домой утром",
            false,
            "мы всё-таки идем домой утром",
        ),
        (
            Russian,
            "скажи по-руски, это",
            "скажи по, русски это",
            false,
            "скажи по-руски, это",
        ),
        // NFD combining marks are never torn off or doubled.
        (
            Russian,
            "вот чёрный дом у реки",
            "вот че\u{0308}рныи\u{0306} дом у реки",
            false,
            "вот чёрный дом у реки",
        ),
        (
            English,
            "we met at the cafe\u{0301} near home",
            "we met at the café near home",
            false,
            "we met at the cafe\u{0301} near home",
        ),
    ] {
        let got = join(a, b, lang, &[], in_pieces, false);
        assert_eq!(got, expected, "{a} | {b}");
        assert!(law_strangers(&got, a, b).is_empty(), "law broke: {got}");
    }
}

#[test]
fn number_words_never_invent_a_number_and_other_fixes_survive() {
    let pipe = TextPipeline::default();

    // Russian: "пятьсот двадцать пять" (525) + "шестьсот двадцать семь" (627) must not make 625.
    // "магозин" -> "магазин" in the same sentence still applies.
    let a0 = "мы идем в магозин за пятьсот двадцать пять рублей";
    let b0 = "мы идем в магазин за шестьсот двадцать семь рублей";
    let cert0 = [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5];
    let got0 = join(a0, b0, Language::Russian, &cert0, false, false);
    assert_eq!(got0, "мы идем в магазин за пятьсот двадцать пять рублей");
    assert_eq!(
        pipe.run(&got0).output.text,
        "Мы идём в магазин за 525 рублей"
    );

    // Russian by ear: "двести двадцать пять" (225) + "сто двадцать семь" (127) must not make 125.
    let a = "мы идем в магозин за двести двадцать пять рублей";
    let b = "мы идем в магазин за сто двадцать семь рублей";
    let cert = [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5];
    let got = join(a, b, Language::Russian, &cert, false, true);
    assert_eq!(got, "мы идем в магазин за двести двадцать пять рублей");
    assert_eq!(
        pipe.run(&got).output.text,
        "Мы идём в магазин за 225 рублей"
    );

    // Russian: a whole number from the second reading IS allowed.
    let a2 = "мы идем в магозин за двадцать пять рублей";
    let b2 = "мы идем в магазин за тридцать пять рублей";
    let got2 = join(a2, b2, Language::Russian, &[], false, false);
    assert_eq!(got2, "мы идем в магазин за тридцать пять рублей");
    assert_eq!(
        pipe.run(&got2).output.text,
        "Мы идём в магазин за 35 рублей"
    );

    // Russian in pieces: mangling two adjacent numbers ("227 1,5 тысячи" vs "1500").
    let a3 = "встреча год двести двадцать семь полторы тысячи оуно чёрный";
    let b3 = "Йод тысяча пятьсот окно чорный";
    let got3 = join(a3, b3, Language::Russian, &[], true, true);
    assert!(
        got3.contains("двести двадцать семь полторы тысячи"),
        "our whole numbers must stay: {got3}"
    );
    assert!(
        law_strangers(
            &pipe.run(&got3).output.text,
            &pipe.run(a3).output.text,
            &pipe.run(b3).output.text,
        )
        .is_empty(),
        "pipeline output broke the law: {}",
        pipe.run(&got3).output.text
    );

    // English: "three hundred and ten" (310) + "two hundred and twenty" (220) must not make 210.
    let ea = "we need three hundred and ten chairs at the harber";
    let eb = "we need two hundred and twenty chairs at the harbor";
    let ecert = [0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5, 0.5, 0.5, 0.5];
    let egot = join(ea, eb, Language::English, &ecert, false, false);
    assert_eq!(egot, "we need three hundred and ten chairs at the harbor");
    assert_eq!(
        pipe.run(&egot).output.text,
        "We need 310 chairs at the harbor"
    );

    // English unconverted side-by-side numbers must not invent "three hundred and five".
    let sa = "we ordered two hundred and five twenty-one items at the harber";
    let sb = "we ordered three hundred and nine twenty-one items at the harbor";
    let scert = [0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5, 0.5, 0.5, 0.5, 0.5];
    let sgot = join(sa, sb, Language::English, &scert, false, false);
    assert_eq!(
        sgot,
        "we ordered two hundred and five twenty-one items at the harbor"
    );
}

#[test]
fn thinking_pauses_never_lowercases_first_letter_of_acronym() {
    let mut samples = vec![0.2; 5 * 16_000];
    samples[16_000..48_000].fill(0.0);
    let sound = Sound {
        samples: &samples,
        rate: 16_000,
        peak: 0.02,
    };
    let take = vec![
        TimedWordSpan {
            text: "Мы".into(),
            start_ms: 100,
            end_ms: 400,
        },
        TimedWordSpan {
            text: "поехали.".into(),
            start_ms: 500,
            end_ms: 800,
        },
        TimedWordSpan {
            text: "МГУ".into(),
            start_ms: 3100,
            end_ms: 3400,
        },
        TimedWordSpan {
            text: "открыт.".into(),
            start_ms: 3600,
            end_ms: 3900,
        },
    ];
    let again = vec![
        TimedWordSpan {
            text: "поехали".into(),
            start_ms: 500,
            end_ms: 800,
        },
        TimedWordSpan {
            text: "мгу".into(),
            start_ms: 1600,
            end_ms: 1900,
        },
    ];
    let mut pauses = Pauses::default();
    for listen in pauses.in_piece(&take, sound, 0, false) {
        pauses.keep(&listen, &again);
    }
    let (settled, _) = pauses
        .settled("Мы поехали. МГУ открыт.", &take)
        .expect("pause stop removed");
    assert_eq!(settled, "Мы поехали МГУ открыт.");
    assert!(!settled.contains("мГУ"));
}

#[test]
fn law_holds_over_a_thousand_generated_pairs() {
    let en = [
        &["don't", "do not", "do", "don\u{2019}t", "dont"][..],
        &["I'm", "I am", "I\u{2019}m", "Im"],
        &["what's", "what is", "what\u{2019}s"],
        &["all-right", "alright", "all right"],
        &["well-known", "well known", "well none", "well\u{2011}known"],
        &["state-of-the-art", "state of the art", "state of the heart"],
        &["iPhone", "Iphone", "IPhone", "Ifon"],
        &["twenty five", "twenty nine", "thirty nine", "twenty-one"],
        &["three hundred and ten", "two hundred and twenty", "310"],
        &["U.S.", "US", "U. S."],
        &["harber", "harbor", "table", "morning", "meeting"],
    ];
    let ru = [
        &["по-русски", "по русски", "по-руски", "по руски"][..],
        &["всё-таки", "все-таки", "все таки", "все токи"],
        &["кое-что", "кое что", "кое-кто", "кое кто"],
        &["чёрный", "черный", "че\u{0308}рныи\u{0306}"],
        &[
            "двести двадцать пять",
            "сто двадцать семь",
            "двести двадцать семь",
        ],
        &["тысяча пятьсот", "полторы тысячи", "1500"],
        &["магозин", "магазин", "утром", "город", "ответ"],
        &["ем", "эм", "во-вот", "вот"],
    ];
    let pipe = TextPipeline::default();
    let mut seed: u64 = 0x2026_1225;
    let mut next = || {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        (seed >> 33) as usize
    };
    for case in 0..1_000 {
        let is_ru = case % 2 == 0;
        let bank: &[&[&str]] = if is_ru { &ru } else { &en };
        let len = 4 + next() % 6;
        let mut chosen = Vec::with_capacity(len);
        for _ in 0..len {
            chosen.push(bank[next() % bank.len()]);
        }
        let a = chosen
            .iter()
            .map(|opts| opts[next() % opts.len()])
            .collect::<Vec<_>>()
            .join(" ");
        let b = chosen
            .iter()
            .map(|opts| opts[next() % opts.len()])
            .collect::<Vec<_>>()
            .join(" ");
        let lang = if is_ru {
            Language::Russian
        } else {
            Language::English
        };
        let cert: Vec<f64> = a
            .split_whitespace()
            .map(|_| if next() % 3 == 0 { 0.99 } else { 0.5 })
            .collect();
        let in_pieces = next() % 2 == 0;
        let with_ear = next() % 2 == 0;
        let first = pipe.run(&a);
        let second = pipe.run(&b);
        let kept = keeping(&a, &first.provenance.after_dictionary, &[]);
        let words = timed(&a);
        let ps = pieces(&a, &cert);
        let score = |text: &str, _: i64, _: i64| -> Option<f32> {
            let mut h: u32 = 2_166_136_261;
            for byte in text.bytes() {
                h = (h ^ u32::from(byte)).wrapping_mul(16_777_619);
            }
            Some(-(((h >> 8) % 1000) as f32 / 1000.0))
        };
        let listener = Listener {
            score: &score,
            length: words.len() as i64 * 400 + 2_000,
        };
        let joined = respell(
            &a,
            &words,
            &ps,
            &b,
            lang,
            &kept,
            in_pieces,
            with_ear.then_some(&listener),
        );
        let join_bad = law_strangers(&joined.text, &a, &b);
        assert!(
            join_bad.is_empty(),
            "case {case}: join broke with {join_bad:?}\n  a: {a}\n  b: {b}\n  j: {}",
            joined.text
        );
        let end_raw = pipe.run(&joined.text).output.text;
        // No invented digit number even before the final mayReplace check.
        let end_raw_bad = law_strangers(&end_raw, &first.output.text, &second.output.text);
        let invented_digits: Vec<&String> = end_raw_bad
            .iter()
            .filter(|w| w.chars().any(|c| c.is_ascii_digit()))
            .collect();
        assert!(
            invented_digits.is_empty(),
            "case {case}: invented number {invented_digits:?}\n  a: {a}\n  b: {b}\n  j: {}\n  end: {end_raw}",
            joined.text
        );
        // With mayReplace's keeps_only_known_words check, end obeys the law completely.
        let final_text =
            if keeps_only_known_words(&end_raw, &first.output.text, &second.output.text) {
                end_raw
            } else {
                first.output.text.clone()
            };
        let end_bad = law_strangers(&final_text, &first.output.text, &second.output.text);
        assert!(
            end_bad.is_empty(),
            "case {case}: end broke with {end_bad:?}\n  a: {a}\n  b: {b}\n  end: {final_text}"
        );
    }
}
