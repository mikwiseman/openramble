//! Keeps the last of two when a person corrects a day, a month or a number out
//! loud: "on Tuesday, no, on Wednesday" becomes "on Wednesday", "за два, нет,
//! за три" becomes "за три".
//!
//! Ported from `ChangeOfMind.swift`, which is the specification.
//!
//! It only deletes, like [`crate::clean`], and only when nothing else can be
//! meant. The two values must be of one kind and stand on the two sides of a
//! word people correct themselves with, set apart the way the recognizer writes
//! it. The words around them stay.
//!
//! **When in doubt, keep.** It leaves the text alone when:
//!
//! - the value being replaced is denied ("not on Tuesday, no, on Wednesday"),
//!   quoted ("he said Tuesday, no, Wednesday"), or part of a vote ("one, no,
//!   two, yes");
//! - the second value says less than the first: "two thousand, no, three",
//!   "$200, no, 300", "5 p.m., no, 6", "5:30, no, 45";
//! - one of the two is a part of something longer: "from 3 to 5, no, from 4 to
//!   6", "at the end of March, no, in April";
//! - the second may be what a sum comes to: "20 times 3, no, 60";
//! - the words between them have another use: "on Friday, that is, tomorrow",
//!   "press 1, wait, 5 seconds";
//! - the second value opens a sentence of its own: "he likes Monday, no,
//!   Tuesday is better".

use crate::clean::{CLOSERS, SENTENCE_ENDING, SPEECH_VERBS, TRAILING_PUNCTUATION};
use crate::letters::{is_capital, lowercase};
use crate::span;
use std::ops::Range;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Kind {
    Weekday,
    RelativeDay,
    Month,
    Number,
    Ordinal,
}

#[derive(Clone, Copy)]
struct Value {
    kind: Kind,
    /// The last token of the value.
    end: usize,
    /// A currency sign, a percent, "p.m." or "тысяч": what the second value
    /// has to say again for the first one to go.
    unit: bool,
    scale: bool,
    length: Length,
}

impl Value {
    fn plain(kind: Kind, end: usize) -> Self {
        Value {
            kind,
            end,
            unit: false,
            scale: false,
            length: Length::default(),
        }
    }
}

/// How many digits a number takes, and how many of its last ones are free for
/// a smaller number: 150 is three and one.
#[derive(Clone, Copy, Default)]
struct Length {
    digits: usize,
    free: usize,
    /// The digits since the last "thousand": the next "hundred" or "thousand"
    /// makes these longer.
    group: usize,
}

impl Length {
    /// Of "150", "5:30", "21st".
    fn of_figures(word: &str) -> Self {
        let figures: String = word.chars().filter(char::is_ascii_digit).collect();
        let figures = figures.trim_start_matches('0');
        let digits = figures.len().max(1);
        let mut free = figures.len() - figures.trim_end_matches('0').len();
        // 5:00 has room for "6" and none for "30".
        if word.contains(':') {
            free = free.min(1);
        }
        // 15 is one word, so "15, no, 9" is not about its last digit.
        if digits == 2 && figures.starts_with('1') && !word.contains(['.', ',', ':']) {
            free = 1;
        }
        Length {
            digits,
            free,
            group: digits,
        }
    }

    /// The next word of a number said in words.
    fn add(&mut self, word: &str) {
        if let Some(zeros) = zeros(word) {
            self.group = self.group.max(1) + zeros;
            self.digits = self.digits.max(self.group);
            self.free += zeros;
            if zeros > 2 {
                self.group = 0;
            }
            return;
        }
        let size = if ONES.contains(&word) {
            1
        } else if HUNDREDS.contains(&word) {
            3
        } else {
            2
        };
        if size > self.free {
            // It does not fit in the zeros: "thirty" in "five thirty".
            self.digits += size;
            self.group += size;
        } else if self.group == 0 {
            self.group = size;
        }
        self.free = size - 1;
    }

    /// "150, no, 60" may mean 160, "twenty-five, no, six" twenty-six.
    fn may_end_in(&self, other: &Length) -> bool {
        other.digits < self.digits && self.free < other.digits
    }
}

struct Cue {
    words: &'static [&'static str],
    /// It may stand with no comma after it: "I mean Tuesday".
    loose: bool,
    /// It may stand with no comma on either side: "в среду вернее в четверг".
    bare: bool,
    /// It may open the next sentence: "On Monday. No, on Tuesday."
    opens: bool,
    /// It has another use, so the two must be of exactly one kind and never a
    /// number: "в 15, то есть в 3 часа", "press 1, wait, 5 seconds", "if it is
    /// 12, make that 14".
    ambiguous: bool,
}

impl Cue {
    /// It may make the first value more exact: "over 200, actually 230".
    fn refines(&self) -> bool {
        self.loose && !["no", "нет", "sorry"].contains(&self.words[0])
    }
}

const fn cue(
    words: &'static [&'static str],
    loose: bool,
    bare: bool,
    opens: bool,
    ambiguous: bool,
) -> Cue {
    Cue {
        words,
        loose,
        bare,
        opens,
        ambiguous,
    }
}

/// Longest first, so "no wait" is read before "no".
const CUES: &[Cue] = &[
    cue(&["wait", "no", "sorry"], false, false, false, false),
    cue(&["oh", "no", "sorry"], false, false, false, false),
    cue(&["no", "i", "mean"], true, false, true, false),
    cue(&["sorry", "i", "mean"], true, false, true, false),
    cue(&["no", "make", "that"], true, false, true, false),
    cue(&["no", "make", "it"], true, false, true, false),
    cue(&["no", "wait"], false, false, true, false),
    cue(&["wait", "no"], false, false, true, false),
    cue(&["oh", "no"], false, false, false, false),
    cue(&["no", "no"], false, false, true, false),
    cue(&["no", "sorry"], false, false, true, false),
    cue(&["sorry", "no"], false, false, true, false),
    cue(&["no", "actually"], true, false, true, false),
    cue(&["or", "rather"], true, true, false, false),
    cue(&["or", "actually"], true, true, false, false),
    cue(&["i", "mean"], true, false, true, false),
    cue(&["make", "that"], true, false, false, true),
    cue(&["no"], false, false, true, false),
    cue(&["sorry"], false, false, true, false),
    cue(&["oops"], false, false, false, false),
    cue(&["wait"], false, false, false, true),
    cue(&["rather"], false, false, false, false),
    cue(&["actually"], true, false, false, false),
    cue(&["ой", "то", "есть"], true, false, false, false),
    cue(&["нет", "то", "есть"], true, false, true, false),
    cue(&["то", "есть", "нет"], false, false, false, false),
    cue(&["хотя", "нет"], false, false, true, false),
    cue(&["нет", "нет"], false, false, true, false),
    cue(&["ой", "нет"], false, false, true, false),
    cue(&["а", "нет"], false, false, true, false),
    cue(&["нет", "извини"], false, false, false, false),
    cue(&["нет", "вернее"], true, false, true, false),
    cue(&["нет", "точнее"], true, false, true, false),
    cue(&["то", "есть"], true, false, false, true),
    cue(&["нет"], false, false, true, false),
    cue(&["ой"], false, false, false, false),
    cue(&["вернее"], true, true, false, false),
    cue(&["точнее"], true, true, false, false),
    cue(&["извини"], false, false, false, false),
    cue(&["извините"], false, false, false, false),
    cue(&["стоп"], false, false, false, false),
    cue(&["подожди"], false, false, false, true),
];

const WEEKDAYS: &[&str] = &[
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
    "понедельник",
    "понедельника",
    "понедельнику",
    "вторник",
    "вторника",
    "вторнику",
    "среда",
    "среду",
    "среды",
    "среде",
    "четверг",
    "четверга",
    "четвергу",
    "пятница",
    "пятницу",
    "пятницы",
    "пятнице",
    "суббота",
    "субботу",
    "субботы",
    "субботе",
    "воскресенье",
    "воскресенья",
    "воскресенью",
];
const RELATIVE_DAYS: &[&str] = &[
    "today",
    "tomorrow",
    "yesterday",
    "сегодня",
    "завтра",
    "послезавтра",
    "вчера",
    "позавчера",
];
/// "May" and "March" are words too, so in English a month counts only with
/// its capital.
const MONTHS: &[&str] = &[
    "january",
    "february",
    "march",
    "april",
    "may",
    "june",
    "july",
    "august",
    "september",
    "october",
    "november",
    "december",
    "январь",
    "января",
    "январе",
    "январю",
    "февраль",
    "февраля",
    "феврале",
    "февралю",
    "март",
    "марта",
    "марте",
    "марту",
    "апрель",
    "апреля",
    "апреле",
    "апрелю",
    "май",
    "мая",
    "мае",
    "маю",
    "июнь",
    "июня",
    "июне",
    "июню",
    "июль",
    "июля",
    "июле",
    "июлю",
    "август",
    "августа",
    "августе",
    "августу",
    "сентябрь",
    "сентября",
    "сентябре",
    "сентябрю",
    "октябрь",
    "октября",
    "октябре",
    "октябрю",
    "ноябрь",
    "ноября",
    "ноябре",
    "ноябрю",
    "декабрь",
    "декабря",
    "декабре",
    "декабрю",
];
const ONES: &[&str] = &[
    "one",
    "two",
    "three",
    "four",
    "five",
    "six",
    "seven",
    "eight",
    "nine",
    "один",
    "одна",
    "одно",
    "одну",
    "одного",
    "два",
    "две",
    "двух",
    "двум",
    "три",
    "трёх",
    "трех",
    "трём",
    "трем",
    "четыре",
    "четырёх",
    "четырех",
    "пять",
    "пяти",
    "шесть",
    "шести",
    "семь",
    "семи",
    "восемь",
    "восьми",
    "девять",
    "девяти",
];
const TEENS: &[&str] = &[
    "ten",
    "eleven",
    "twelve",
    "thirteen",
    "fourteen",
    "fifteen",
    "sixteen",
    "seventeen",
    "eighteen",
    "nineteen",
    "десять",
    "десяти",
    "одиннадцать",
    "одиннадцати",
    "двенадцать",
    "двенадцати",
    "тринадцать",
    "тринадцати",
    "четырнадцать",
    "четырнадцати",
    "пятнадцать",
    "пятнадцати",
    "шестнадцать",
    "шестнадцати",
    "семнадцать",
    "семнадцати",
    "восемнадцать",
    "восемнадцати",
    "девятнадцать",
    "девятнадцати",
];
const TENS: &[&str] = &[
    "twenty",
    "thirty",
    "forty",
    "fifty",
    "sixty",
    "seventy",
    "eighty",
    "ninety",
    "двадцать",
    "двадцати",
    "тридцать",
    "тридцати",
    "сорок",
    "сорока",
    "пятьдесят",
    "пятидесяти",
    "шестьдесят",
    "шестидесяти",
    "семьдесят",
    "семидесяти",
    "восемьдесят",
    "восьмидесяти",
    "девяносто",
];
const HUNDREDS: &[&str] = &[
    "сто",
    "ста",
    "двести",
    "триста",
    "четыреста",
    "пятьсот",
    "шестьсот",
    "семьсот",
    "восемьсот",
    "девятьсот",
];
/// With the zeros each one adds.
const SCALES: &[(&str, usize)] = &[
    ("hundred", 2),
    ("thousand", 3),
    ("million", 6),
    ("billion", 9),
    ("тысяча", 3),
    ("тысячи", 3),
    ("тысяч", 3),
    ("тысячу", 3),
    ("миллион", 6),
    ("миллиона", 6),
    ("миллионов", 6),
    ("миллиард", 9),
    ("миллиарда", 9),
    ("миллиардов", 9),
];
const UNITS: &[&str] = &[
    "am",
    "pm",
    "a.m",
    "p.m",
    "o'clock",
    "o’clock",
    "percent",
    "dollars",
    "euros",
    "pounds",
    "утра",
    "вечера",
    "дня",
    "ночи",
    "процент",
    "процента",
    "процентов",
    "рублей",
    "рубля",
    "рубль",
    "долларов",
    "доллара",
    "евро",
];
const PREPOSITIONS: &[&str] = &[
    "on",
    "at",
    "in",
    "by",
    "for",
    "from",
    "to",
    "until",
    "till",
    "before",
    "after",
    "since",
    "around",
    "about",
    "within",
    "with",
    "under",
    "over",
    "в",
    "во",
    "на",
    "к",
    "ко",
    "до",
    "после",
    "с",
    "со",
    "от",
    "по",
    "за",
    "через",
    "около",
    "примерно",
];
const DETERMINERS: &[&str] = &[
    "the",
    "next",
    "this",
    "last",
    "следующий",
    "следующую",
    "следующее",
    "следующей",
    "следующего",
    "этот",
    "эту",
    "это",
    "прошлый",
    "прошлую",
    "прошлое",
];
/// Prepositions a day like "tomorrow" stands without.
const DROPPED_BEFORE_RELATIVE_DAY: &[&str] = &[
    "on", "next", "this", "last", "в", "во", "эту", "этот", "это",
];
/// Words that join a value to another, besides the prepositions.
const JOINERS: &[&str] = &["and", "or", "through", "x", "и", "или", "х"];
/// "Over 200" stays true when the number turns out to be 230.
const APPROXIMATE: &[&str] = &[
    "over",
    "under",
    "about",
    "around",
    "almost",
    "nearly",
    "than",
    "около",
    "примерно",
    "почти",
    "больше",
    "меньше",
    "более",
    "менее",
    "свыше",
    "чем",
];
/// A day that is taken is as good as denied: "closed on Sunday, sorry, Monday".
const NEGATIONS: &[&str] = &[
    "not",
    "never",
    "cannot",
    "without",
    "neither",
    "nor",
    "не",
    "ни",
    "нельзя",
    "без",
    "нет",
    "no",
    "closed",
    "busy",
    "full",
    "unlikely",
    "hardly",
    "doubt",
    "instead",
    "закрыт",
    "закрыта",
    "закрыто",
    "закрыты",
    "занят",
    "занята",
    "занято",
    "заняты",
    "вряд",
    "вместо",
];
const VOTES: &[&str] = &["yes", "yeah", "yep", "yup", "да", "ага", "угу"];
/// An answer, when it stands alone after the second value.
const ANSWERS: &[&str] = &[
    "maybe",
    "perhaps",
    "sure",
    "fine",
    "возможно",
    "наверное",
    "можно",
];
/// Words that give the second value a sentence of its own or add it to the
/// first.
const VERBS_AFTER_VALUE: &[&str] = &[
    "is",
    "isn't",
    "isn’t",
    "are",
    "aren't",
    "aren’t",
    "was",
    "wasn't",
    "were",
    "will",
    "won't",
    "won’t",
    "would",
    "works",
    "doesn't",
    "doesn’t",
    "does",
    "has",
    "can",
    "can't",
    "can’t",
    "might",
    "should",
    "sounds",
    "seems",
    "looks",
    "suits",
    "лучше",
    "удобнее",
    "подходит",
    "будет",
    "был",
    "была",
    "было",
    "не",
    "занят",
    "занята",
    "i",
    "we",
    "he",
    "she",
    "they",
    "you",
    "it",
    "there",
    "too",
    "also",
    "as",
    "я",
    "мы",
    "он",
    "она",
    "они",
    "ты",
    "вы",
    "мне",
    "нам",
    "меня",
    "нас",
    "могу",
    "смогу",
    "тоже",
    "также",
];
/// What "one" follows when it is a number and not "the big one".
const BEFORE_ONE: &[&str] = &[
    "me",
    "us",
    "need",
    "want",
    "take",
    "buy",
    "get",
    "have",
    "book",
    "add",
    "order",
    "send",
    "make",
    "bring",
    "number",
    "page",
    "chapter",
    "room",
    "step",
    "just",
    "only",
    "for",
    "at",
    "to",
    "in",
    "about",
    "around",
    "by",
    "мне",
    "нам",
    "нужен",
    "нужна",
    "нужно",
    "закажи",
    "возьми",
    "купи",
    "добавь",
    "дай",
    "номер",
    "страница",
    "глава",
    "на",
    "в",
    "за",
    "до",
    "к",
    "через",
    "около",
    "примерно",
];

/// What stands between two numbers of a sum.
const SIGNS: &[&str] = &["plus", "minus", "times", "плюс", "минус"];
/// "Умножаем", "поделить", "divided".
const SUM_STEMS: &[&str] = &[
    "умнож",
    "домнож",
    "перемнож",
    "дели",
    "делю",
    "делен",
    "делён",
    "подели",
    "поделю",
    "поделен",
    "поделён",
    "раздели",
    "разделю",
    "разделен",
    "разделён",
    "multipl",
    "divid",
];

struct Token {
    separator: String,
    text: String,
    word: String,
    /// Punctuation after the word: "," in "Tuesday,".
    trail: String,
    is_protected: bool,
    is_capitalized: bool,
    /// No quote and no bracket around the word.
    is_plain: bool,
}

impl Token {
    fn new(separator: String, text: String, is_protected: bool) -> Self {
        let opened = text.trim_start_matches(|c: char| CLOSERS.contains(&c) || "«“‘(".contains(c));
        let body = opened
            .trim_end_matches(|c: char| TRAILING_PUNCTUATION.contains(&c) || CLOSERS.contains(&c));
        let trail = opened[body.len()..].to_string();
        let is_plain = opened.len() == text.len() && !trail.chars().any(|c| CLOSERS.contains(&c));
        Token {
            word: lowercase(body),
            is_capitalized: body.chars().next().is_some_and(is_capital),
            trail,
            is_plain,
            separator,
            is_protected,
            text,
        }
    }

    fn ends_sentence(&self) -> bool {
        self.trail.chars().any(|c| SENTENCE_ENDING.contains(&c))
    }

    fn is_lead(&self) -> bool {
        let word = self.word.as_str();
        self.trail.is_empty()
            && !self.is_protected
            && (PREPOSITIONS.contains(&word) || DETERMINERS.contains(&word))
    }
}

pub fn apply(text: &str) -> String {
    let mut tokens = split(text);
    let mut changed = false;
    let mut index = 0;
    while index + 2 < tokens.len() {
        let Some(removal) = correction(index, &tokens) else {
            index += 1;
            continue;
        };
        index = removal.start.saturating_sub(1);
        remove(removal, &mut tokens);
        changed = true;
    }
    if !changed {
        return text.to_string();
    }
    tokens
        .iter()
        .flat_map(|token| [token.separator.as_str(), token.text.as_str()])
        .collect()
}

/// The tokens to delete when the value ending at `end` is taken back by what
/// follows it.
fn correction(end: usize, tokens: &[Token]) -> Option<Range<usize>> {
    let closing = tokens[end].trail.as_str();
    if !matches!(closing, "," | "." | "") {
        return None;
    }
    CUES.iter().find_map(|cue| {
        let after_cue = end + 1 + cue.words.len();
        if after_cue >= tokens.len() || !reads(cue, end + 1, tokens) {
            return None;
        }
        let set_apart = match closing {
            "," => true,
            "" => cue.bare,
            _ => cue.opens,
        };
        if !set_apart {
            return None;
        }
        correction_by(cue, end, after_cue, tokens)
    })
}

fn reads(cue: &Cue, start: usize, tokens: &[Token]) -> bool {
    cue.words.iter().enumerate().all(|(offset, word)| {
        let token = &tokens[start + offset];
        let is_last = offset + 1 == cue.words.len();
        token.word == *word
            && !token.is_protected
            && (token.trail == "," || (token.trail.is_empty() && (!is_last || cue.loose)))
    })
}

fn correction_by(
    cue: &Cue,
    end: usize,
    after_cue: usize,
    tokens: &[Token],
) -> Option<Range<usize>> {
    // "six people, no, eight people": the noun is said again.
    let shapes: &[(bool, usize)] = if end > 0 {
        &[(false, end), (true, end - 1)]
    } else {
        &[(false, end)]
    };
    for &(noun, last) in shapes {
        if noun && !tokens[end - 1].trail.is_empty() {
            continue;
        }
        // The whole value or nothing: "двадцать пять, нет, шесть" is not about
        // "пять".
        let Some((start, old)) = (last.saturating_sub(4)..=last)
            .filter_map(|start| value(start, tokens).map(|value| (start, value)))
            .find(|(_, value)| value.end == last)
        else {
            continue;
        };
        if noun && old.kind != Kind::Number {
            continue;
        }
        if start > 0
            && !tokens[start - 1].ends_sentence()
            && is_one(&tokens[start].word)
            && !BEFORE_ONE.contains(&tokens[start - 1].word.as_str())
        {
            return None;
        }
        let Some((new, from)) = replacement(&old, start, after_cue, cue, tokens) else {
            continue;
        };
        if noun {
            let again = tokens[new.end].trail.is_empty()
                && tokens
                    .get(new.end + 1)
                    .is_some_and(|token| same_noun(&tokens[end].word, &token.word));
            if !again {
                continue;
            }
        }
        let clear = !is_part(&old, start, from, &new, tokens)
            && is_safe(&old, start, from, &new, end, cue, tokens);
        return clear.then_some(from..after_cue);
    }
    None
}

/// The second value and where the deletion starts.
fn replacement(
    old: &Value,
    start: usize,
    after_cue: usize,
    cue: &Cue,
    tokens: &[Token],
) -> Option<(Value, usize)> {
    // The words before the first value said again: "room five, no, room six".
    for count in (1..=start.min(3)).rev() {
        if after_cue + count >= tokens.len() {
            continue;
        }
        let said = (0..count).all(|offset| {
            let before = &tokens[start - count + offset];
            let again = &tokens[after_cue + offset];
            before.word == again.word
                && !before.word.is_empty()
                && before.trail.is_empty()
                && again.trail.is_empty()
        });
        if !said {
            continue;
        }
        if let Some(new) = value(after_cue + count, tokens) {
            if corrects(old, start, &new, after_cue + count, cue, tokens) {
                return Some((new, start - count));
            }
        }
    }

    let mut lead = 0;
    while lead < 3 && tokens.get(after_cue + lead).is_some_and(Token::is_lead) {
        lead += 1;
    }
    if after_cue + lead >= tokens.len() {
        return None;
    }
    let new = value(after_cue + lead, tokens)?;
    if !corrects(old, start, &new, after_cue + lead, cue, tokens) {
        return None;
    }
    let mut before = 0;
    while before < 3 && before < start && tokens[start - before - 1].is_lead() {
        before += 1;
    }
    let earlier = (start - before)..start;

    if lead == 0 {
        if before == 0 {
            return Some((new, start));
        }
        let last = tokens[start - 1].word.as_str();
        // "The day after tomorrow, no, Friday" would leave "the day after
        // Friday".
        if old.kind == Kind::RelativeDay && matches!(last, "after" | "before") {
            return None;
        }
        if new.kind == Kind::RelativeDay {
            if DROPPED_BEFORE_RELATIVE_DAY.contains(&last) {
                return Some((new, start - 1));
            }
            // "С понедельника, нет, завтра" would leave "с завтра".
            let fits = !matches!(last, "с" | "со" | "к" | "ко" | "the");
            return fits.then_some((new, start));
        }
        // "во вторник, нет, среду" would leave "во среду".
        let next = tokens[after_cue].word.as_str();
        if matches!(last, "во" | "со" | "ко") || (last == "в" && next.starts_with("вт")) {
            return None;
        }
        return Some((new, start));
    }
    let first = tokens[after_cue].word.as_str();
    if let Some(same) = earlier
        .clone()
        .find(|&index| same_lead(&tokens[index].word, first))
    {
        return Some((new, same));
    }
    if PREPOSITIONS.contains(&first) {
        // Another preposition does not say how much goes with the first value:
        // "at the end of March, no, in April".
        let is_alone = before == 0
            && (start == 0 || tokens[start - 1].ends_sentence() || old.kind == Kind::RelativeDay);
        return is_alone.then_some((new, start));
    }
    let determiners_only = earlier.clone().find(|&index| {
        (index..start).all(|index| DETERMINERS.contains(&tokens[index].word.as_str()))
    });
    Some((new, determiners_only.unwrap_or(start)))
}

fn corrects(
    old: &Value,
    start: usize,
    new: &Value,
    new_start: usize,
    cue: &Cue,
    tokens: &[Token],
) -> bool {
    let is_day = |kind| matches!(kind, Kind::Weekday | Kind::RelativeDay);
    if old.kind != new.kind && !(is_day(old.kind) && is_day(new.kind) && !cue.ambiguous) {
        return false;
    }
    if cue.ambiguous && !matches!(old.kind, Kind::Weekday | Kind::Month) {
        return false;
    }
    // The same value again corrects nothing.
    let same = tokens[start..=old.end]
        .iter()
        .map(|token| &token.word)
        .eq(tokens[new_start..=new.end].iter().map(|token| &token.word));
    !(same
        || (old.unit && !new.unit)
        || (old.scale && !new.scale)
        || old.length.may_end_in(&new.length))
}

/// Whether one of the two is a part of something longer: then it is not clear
/// how much of it goes.
fn is_part(old: &Value, start: usize, from: usize, new: &Value, tokens: &[Token]) -> bool {
    let is_joiner = |token: &Token| JOINERS.contains(&token.word.as_str());
    let kind = |index: usize| value(index, tokens).map(|value| value.kind);
    // "3 to 5, no, 4 to 6": the second goes on.
    let mut next = new.end + 1;
    while next < tokens.len().min(new.end + 4)
        && tokens[next - 1].trail.is_empty()
        && (tokens[next].is_lead() || is_joiner(&tokens[next]))
    {
        next += 1;
    }
    if next < tokens.len() && tokens[next - 1].trail.is_empty() && kind(next) == Some(new.kind) {
        return true;
    }

    // "Monday and Tuesday, no, Wednesday", "10 000, нет, 15 000".
    if from == 0 {
        return false;
    }
    let is_joined = is_joiner(&tokens[from - 1]) && tokens[from - 1].trail.is_empty();
    let Some(previous) = from.checked_sub(if is_joined { 2 } else { 1 }) else {
        return false;
    };
    let before = &tokens[previous];
    if !(is_joined || from == start) || !before.trail.is_empty() || before.is_lead() {
        return false;
    }
    if kind(previous) == Some(old.kind) {
        return true;
    }
    if old.kind != Kind::Number {
        return false;
    }
    // "тысяча пятьсот, нет, две тысячи"
    if is_number_word(&before.word) {
        return true;
    }
    // "1 hour 30, no, 2 hours": the unit is said again.
    let unit = if new.unit { new.end } else { new.end + 1 };
    let stem: String = before.word.chars().take(3).collect();
    stem.chars().count() == 3
        && tokens
            .get(unit)
            .is_some_and(|token| token.word.starts_with(&stem))
}

fn is_safe(
    old: &Value,
    start: usize,
    from: usize,
    new: &Value,
    end: usize,
    cue: &Cue,
    tokens: &[Token],
) -> bool {
    // A bracket or a quote among them has its pair somewhere else.
    if tokens[from..=new.end]
        .iter()
        .any(|token| token.is_protected || !token.is_plain)
    {
        return false;
    }
    // The second may be what a sum comes to: "0,08 умножу на 20. Нет, 1,6".
    if old.kind == Kind::Number && from == start && ends_a_sum(start, tokens) {
        return false;
    }
    // With no comma it may compare: "GPT 5 точнее 4".
    if tokens[end].trail.is_empty() && old.kind == Kind::Number && from == start {
        return false;
    }
    // A correction in the next sentence has to be all of that sentence.
    if tokens[end].trail == "." && !tokens[new.end].ends_sentence() {
        return false;
    }
    let mut sentence_start = from;
    while sentence_start > 0 && !tokens[sentence_start - 1].ends_sentence() {
        sentence_start -= 1;
    }
    let mut sentence_end = new.end;
    while sentence_end + 1 < tokens.len() && !tokens[sentence_end].ends_sentence() {
        sentence_end += 1;
    }
    let before = &tokens[sentence_start..from];
    if crate::literal::quoted(
        before,
        &tokens[from],
        &tokens[new.end + 1..sentence_end + 1],
        old.kind == Kind::Number,
        |t| &t.text,
        |t| &t.word,
    ) {
        return false;
    }
    let number = old.kind == Kind::Number;
    if number || matches!(old.kind, Kind::Weekday | Kind::RelativeDay | Kind::Month) {
        if crate::literal::keep_both(before.iter().map(|t| t.word.as_str()), false, number) {
            return false;
        }
        if (!number || before.is_empty())
            && sentence_start > 0
            && matches!(tokens[sentence_start - 1].trail.as_str(), "." | "!")
        {
            let mut previous = sentence_start - 1;
            while previous > 0 && !tokens[previous - 1].ends_sentence() {
                previous -= 1;
            }
            let request = &tokens[previous..sentence_start];
            if request.iter().all(|t| t.is_plain && !t.is_protected)
                && crate::literal::keep_both(request.iter().map(|t| t.word.as_str()), true, number)
            {
                return false;
            }
        }
    }
    if tokens[sentence_start..=sentence_end]
        .iter()
        .any(|token| VOTES.contains(&token.word.as_str()))
    {
        return false;
    }
    // "На среду, нет, на четверг есть": what there is and what there is not.
    let says = (sentence_start..=sentence_end).any(|index| {
        tokens[index].word == "есть" && (index == 0 || tokens[index - 1].word != "то")
    });
    if says {
        return false;
    }
    // "Question one, no, question two, no", "Monday, no, Tuesday, maybe".
    let is_answered = (new.end + 1..=sentence_end).any(|index| {
        let word = tokens[index].word.as_str();
        tokens[index - 1].trail == ","
            && (ANSWERS.contains(&word) || (index == sentence_end && matches!(word, "no" | "нет")))
    });
    if is_answered {
        return false;
    }

    for token in tokens[sentence_start..start].iter().rev() {
        if !token.trail.is_empty() {
            break;
        }
        let word = token.word.as_str();
        if NEGATIONS.contains(&word) || word.ends_with("n't") || word.ends_with("n’t") {
            return false;
        }
    }
    if from > sentence_start {
        let before = &tokens[from - 1];
        if matches!(before.trail.as_str(), "" | ":") {
            let word = before.word.as_str();
            if SPEECH_VERBS.contains(&word) || (cue.refines() && APPROXIMATE.contains(&word)) {
                return false;
            }
        }
        if tokens[new.end].trail.is_empty() && new.end + 1 < tokens.len() {
            // "У меня врач" says whose day it is, as "I" does.
            let next = if tokens[new.end + 1].word == "у" {
                (new.end + 2).min(tokens.len() - 1)
            } else {
                new.end + 1
            };
            let word = tokens[next].word.as_str();
            // "I'm" counts as "I".
            let stem = word.split(['\'', '’']).next().unwrap_or(word);
            if VERBS_AFTER_VALUE.contains(&word) || VERBS_AFTER_VALUE.contains(&stem) {
                return false;
            }
        }
    }
    true
}

/// Whether a sum leads up to the number at `start`: "48 plus 12", "6 на 8",
/// "умножу на 8". "С 3 на 5" moves something, and "минус 5" alone is a number
/// with its sign.
fn ends_a_sum(start: usize, tokens: &[Token]) -> bool {
    let before = |back: usize| {
        start
            .checked_sub(back)
            .filter(|&index| !tokens[index + 1..start].iter().any(Token::ends_sentence))
            .map(|index| &tokens[index])
            .filter(|token| token.trail.is_empty())
            .map_or("", |token| token.word.as_str())
    };
    let is_number = |word: &str| signed_digits(word).is_some() || is_number_word(word);
    if SIGNS.contains(&before(1)) {
        return (2..=3).any(|back| is_number(before(back)));
    }
    if !matches!(before(1), "на" | "by") {
        return false;
    }
    // A bill or a team is being split, not a number.
    if matches!(
        (before(1), before(2)),
        ("на", "счёт" | "счет" | "команду") | ("by", "bill")
    ) {
        return false;
    }
    // A change can name the item too: "Переставьте задачу 12 на 5".
    if before(1) == "на"
        && is_number(before(2))
        && (before(3) == "в" || (3..=4).any(|back| changes_number(before(back))))
    {
        return false;
    }
    (is_number(before(2)) && !matches!(before(3), "с" | "со" | "от" | "from"))
        || (2..=4).any(|back| SUM_STEMS.iter().any(|stem| before(back).starts_with(stem)))
}

/// The imperative (also polite) or infinitive of a change, never just
/// any imperative: "посчитайте 6 на 8" is still a sum.
fn changes_number(word: &str) -> bool {
    let verb = word.strip_suffix("те").unwrap_or(word);
    let stem = ["ить", "ять", "ти", "и", "яй", "ь"]
        .iter()
        .find_map(|ending| verb.strip_suffix(ending));
    matches!(
        stem,
        Some("замен" | "измен" | "помен" | "исправ" | "перенес" | "перестав")
    )
}

fn value(index: usize, tokens: &[Token]) -> Option<Value> {
    let token = &tokens[index];
    let word = token.word.as_str();
    if word.is_empty() {
        return None;
    }
    if WEEKDAYS.contains(&word) {
        return Some(Value::plain(Kind::Weekday, index));
    }
    if RELATIVE_DAYS.contains(&word) {
        return Some(Value::plain(Kind::RelativeDay, index));
    }
    if MONTHS.contains(&word) && (token.is_capitalized || !word.is_ascii()) {
        return Some(Value::plain(Kind::Month, index));
    }
    if is_digit_ordinal(word) {
        let mut result = Value::plain(Kind::Ordinal, index);
        result.length = Length::of_figures(word);
        return Some(result);
    }
    number(index, tokens)
}

fn number(index: usize, tokens: &[Token]) -> Option<Value> {
    let mut result = Value::plain(Kind::Number, index);
    if let Some(unit) = signed_digits(&tokens[index].word) {
        result.unit = unit;
        result.length = Length::of_figures(&tokens[index].word);
    } else {
        let mut end = index;
        let mut words = 0;
        while end < tokens.len() && is_number_word(&tokens[end].word) {
            for part in tokens[end].word.split('-') {
                result.length.add(part);
                words += 1;
            }
            result.scale |= zeros(&tokens[end].word).is_some();
            end += 1;
            if !tokens[end - 1].trail.is_empty() {
                break;
            }
        }
        if words == 0 || (zeros(&tokens[index].word).is_some() && words != 1) {
            return None;
        }
        result.end = end - 1;
    }
    let next = |end: usize| {
        tokens
            .get(end + 1)
            .filter(|_| tokens[end].trail.is_empty())
            .map_or("", |token| token.word.as_str())
    };
    if zeros(next(result.end)).is_some() {
        result.length.add(next(result.end));
        result.end += 1;
        result.scale = true;
    }
    if UNITS.contains(&next(result.end)) {
        result.end += 1;
        result.unit = true;
    }
    Some(result)
}

/// How many zeros "hundred" or "thousand" adds.
fn zeros(word: &str) -> Option<usize> {
    SCALES
        .iter()
        .find(|(scale, _)| *scale == word)
        .map(|(_, zeros)| *zeros)
}

fn is_number_word(word: &str) -> bool {
    !word.is_empty()
        && word.split('-').all(|part| {
            zeros(part).is_some()
                || [ONES, TEENS, TENS, HUNDREDS]
                    .iter()
                    .any(|list| list.contains(&part))
        })
}

/// "200", "$300", "5:30", "20%", "1,500": whether it carries a sign.
fn signed_digits(word: &str) -> Option<bool> {
    let mut body = word;
    let mut unit = false;
    if let Some(rest) = body.strip_prefix(['$', '€', '£', '₽']) {
        unit = true;
        body = rest;
    }
    if let Some(rest) = body.strip_suffix(['%', '$', '€', '£', '₽']) {
        unit = true;
        body = rest;
    }
    let is_digit = |c: char| c.is_ascii_digit();
    let reads = body.starts_with(is_digit)
        && body.ends_with(is_digit)
        && body
            .chars()
            .all(|c| is_digit(c) || matches!(c, ',' | '.' | ':'));
    reads.then_some(unit)
}

/// "5th", "22nd", "5-го".
fn is_digit_ordinal(word: &str) -> bool {
    let ending = word.trim_start_matches(|c: char| c.is_ascii_digit());
    ending.len() < word.len()
        && [
            "st", "nd", "rd", "th", "-го", "-е", "-й", "-му", "-м", "-я", "-ю",
        ]
        .contains(&ending)
}

fn is_one(word: &str) -> bool {
    ["one", "один", "одна", "одно", "одну", "одного"].contains(&word)
}

fn same_lead(first: &str, second: &str) -> bool {
    first == second
        || [("в", "во"), ("к", "ко"), ("с", "со")]
            .iter()
            .any(|&(short, long)| {
                (first, second) == (short, long) || (first, second) == (long, short)
            })
}

/// "people" and "people", "варианта" and "вариантов".
fn same_noun(first: &str, second: &str) -> bool {
    let (first, second): (Vec<char>, Vec<char>) =
        (first.chars().collect(), second.chars().collect());
    first.len() >= 3
        && second.len() >= 3
        && (first == second || (first.len() >= 5 && second.len() >= 5 && first[..5] == second[..5]))
}

fn split(text: &str) -> Vec<Token> {
    let characters: Vec<char> = text.chars().collect();
    let spans = span::detect(text);
    let mut tokens = Vec::new();
    let mut separator = String::new();
    let mut index = 0;
    while index < characters.len() {
        if characters[index].is_whitespace() {
            separator.push(characters[index]);
            index += 1;
            continue;
        }
        let start = index;
        while index < characters.len() && !characters[index].is_whitespace() {
            index += 1;
        }
        let is_protected = spans
            .iter()
            .any(|span| span.start < index && span.end > start);
        let word = characters[start..index].iter().collect();
        tokens.push(Token::new(
            std::mem::take(&mut separator),
            word,
            is_protected,
        ));
    }
    if !separator.is_empty() {
        tokens.push(Token::new(separator, String::new(), false));
    }
    tokens
}

fn remove(range: Range<usize>, tokens: &mut Vec<Token>) {
    let at = range.start;
    // What opened the sentence was a capital: the word that opens it now gets it.
    let opens_sentence = at == 0 || tokens[at - 1].ends_sentence();
    let was_capitalized = tokens[at].is_capitalized;
    let separator = std::mem::take(&mut tokens[at].separator);
    tokens.drain(range);
    let next = &tokens[at];
    let mut text = next.text.clone();
    if opens_sentence && was_capitalized {
        let mut characters = text.chars();
        if let Some(letter) = characters.next().filter(|letter| letter.is_lowercase()) {
            text = letter.to_uppercase().chain(characters).collect();
        }
    }
    tokens[at] = Token::new(separator, text, next.is_protected);
}

#[cfg(test)]
mod tests {
    use super::apply;

    #[test]
    fn the_last_value_is_the_one_meant() {
        for (said, meant) in [
            (
                "Let's meet on Tuesday, no, Wednesday.",
                "Let's meet on Wednesday.",
            ),
            (
                "Let's meet on Tuesday, no, on Wednesday at 5.",
                "Let's meet on Wednesday at 5.",
            ),
            (
                "Send it on Monday, sorry, Tuesday morning.",
                "Send it on Tuesday morning.",
            ),
            (
                "Call me on Friday, wait, no, Thursday.",
                "Call me on Thursday.",
            ),
            (
                "The demo is on Thursday, no wait, Friday.",
                "The demo is on Friday.",
            ),
            (
                "I fly out on Sunday, or rather, Saturday.",
                "I fly out on Saturday.",
            ),
            (
                "The release is on Monday, I mean Tuesday.",
                "The release is on Tuesday.",
            ),
            (
                "The release is on Monday. I mean Tuesday.",
                "The release is on Tuesday.",
            ),
            ("It is on Monday. No, on Tuesday.", "It is on Tuesday."),
            (
                "Tuesday, no, Wednesday works for me.",
                "Wednesday works for me.",
            ),
            ("By next Monday, no, by Tuesday.", "By Tuesday."),
            (
                "Let's meet on Tuesday, no, tomorrow.",
                "Let's meet tomorrow.",
            ),
            ("Do it by Tuesday, no, tomorrow.", "Do it by tomorrow."),
            ("Monday, no, Tuesday, no, Wednesday.", "Wednesday."),
            (
                "The deadline is March, no, April.",
                "The deadline is April.",
            ),
            ("It starts in June, sorry, in July.", "It starts in July."),
            (
                "Book a table for six, no, eight people.",
                "Book a table for eight people.",
            ),
            (
                "Book a table for six people, no, eight people.",
                "Book a table for eight people.",
            ),
            ("Move the call to 3, no, 4 p.m.", "Move the call to 4 p.m."),
            ("We need five, I mean, six laptops.", "We need six laptops."),
            ("The budget is 200, no, $300.", "The budget is $300."),
            ("Let's do it at 10, actually, 11.", "Let's do it at 11."),
            (
                "Set the timer for 20, no, 30 minutes.",
                "Set the timer for 30 minutes.",
            ),
            ("Give me one, no, two copies.", "Give me two copies."),
            (
                "Open chapter three, no, chapter four.",
                "Open chapter four.",
            ),
            ("On the 5th, no, the 6th of May.", "On the 6th of May."),
            (
                "Давай встретимся во вторник, нет, в среду.",
                "Давай встретимся в среду.",
            ),
            (
                "Перенеси звонок на три, нет, на четыре.",
                "Перенеси звонок на четыре.",
            ),
            (
                "Забронируй стол на шесть, нет, на восемь человек.",
                "Забронируй стол на восемь человек.",
            ),
            ("Дедлайн в марте, нет, в апреле.", "Дедлайн в апреле."),
            (
                "Отправь это в понедельник, ой, во вторник утром.",
                "Отправь это во вторник утром.",
            ),
            (
                "Нам нужно 5, точнее, 6 ноутбуков.",
                "Нам нужно 6 ноутбуков.",
            ),
            (
                "Позвони мне в пятницу, хотя нет, в четверг.",
                "Позвони мне в четверг.",
            ),
            ("Бюджет 200, нет, триста тысяч.", "Бюджет триста тысяч."),
            (
                "Презентация в четверг, то есть в пятницу.",
                "Презентация в пятницу.",
            ),
            (
                "я улетаю в воскресенье вернее в субботу",
                "я улетаю в субботу",
            ),
            (
                "Закажи три варианта, нет, пять вариантов.",
                "Закажи пять вариантов.",
            ),
            (
                "Мы встречаемся завтра, нет, послезавтра.",
                "Мы встречаемся послезавтра.",
            ),
            (
                "Plan:\nTuesday, no, Wednesday.\nDone.",
                "Plan:\nWednesday.\nDone.",
            ),
            ("  At five, no, at six.  ", "  At six.  "),
            (
                "(On Tuesday, no, on Wednesday.)",
                "(On Tuesday, no, on Wednesday.)",
            ),
            ("See “five, no, six”.", "See “five, no, six”."),
        ] {
            assert_eq!(apply(said), meant);
        }
    }

    /// Nothing is lost when the correction could be something else.
    #[test]
    fn keeps_what_could_be_meant() {
        for said in [
            "Not on Tuesday, no, on Wednesday.",
            "I can't do Tuesday, no, Wednesday.",
            "He said Tuesday, no, Wednesday.",
            "Say Tuesday, no, Wednesday.",
            "One, no, two, yes, three, no.",
            "Let's do Monday, no, Tuesday is better.",
            "It costs $200, no, 300.",
            "Come at 5 p.m., no, 6.",
            "Send two thousand, no, three.",
            "He is twenty-five, no, six.",
            "He is 25, no, 6.",
            "I like the big one, no, two of them.",
            "On Friday, that is, tomorrow.",
            "We may, no, March is better.",
            "Tuesday, no Wednesday meeting this week.",
            "Five, no six people came.",
            "Is it Tuesday? No, Wednesday.",
            "It is Tuesday. No, Wednesday is my day off.",
            "On Tuesday, no, on Tuesday.",
            "At three, no, on Friday.",
            "There are five, no, blue ones.",
            "I need milk, no, bread.",
            "Не во вторник, нет, в среду.",
            "Встреча в 15, то есть в 3 часа.",
            "Приеду в пятницу, то есть завтра.",
            "Он сказал вторник, нет, среда.",
            "Во вторник, нет, среду.",
            "Двести тысяч, нет, триста.",
            "Двадцать пять, нет, шесть.",
            "Вопрос один, нет, два, да.",
            "На среду, нет, на четверг есть.",
            "",
            "Tuesday,",
            "Tuesday, no,",
            "Tuesday, no, ",
        ] {
            assert_eq!(apply(said), said);
        }
    }

    /// It has to be clear which words the person takes back.
    #[test]
    fn keeps_every_word_when_the_part_taken_back_is_not_clear() {
        for said in [
            // A range or a pair said again: how much of the first goes is not said.
            "Let's meet from 3 to 5, no, from 4 to 6.",
            "Change lines 10 to 20, no, 30 to 40.",
            "We meet on Monday and Wednesday, no, Tuesday and Thursday.",
            "It takes five or six, no, seven or eight days.",
            "Встреча с 3 до 5, нет, с 4 до 6.",
            "Занятия в понедельник и среду, нет, во вторник и четверг.",
            "Размер 5 на 10, нет, 6 на 12.",
            "Занятия в понедельник и в среду, нет, в четверг и в пятницу.",
            // Another preposition does not answer to the words before the first value.
            "We launch at the end of March, no, in April.",
            "We need it by the end of May, no, by June.",
            "We finish in early March, no, in April.",
            "Мы запускаемся в конце марта, нет, в апреле.",
            "Приеду 25 декабря, нет, в январе.",
            "Сдадим к концу мая, нет, к июню.",
            // The second may be only the end of the first.
            "Meet me at 5:30, no, 45.",
            "The bill was 230, no, 40.",
            "It happened in 2015, no, 16.",
            "My flight is at six fifteen, no, twenty.",
            "On May 21st, no, 2nd.",
            "Это стоит сто двадцать, нет, тридцать.",
            "Самолёт в шесть пятнадцать, нет, двадцать.",
            "Номер восемь девятьсот двенадцать, нет, тринадцать.",
            "Приеду 25-го, нет, 6-го.",
            // The first is only the end of a bigger one.
            "We had two hundred and fifty, no, three hundred.",
            "It takes 1 hour 30, no, 2 hours.",
            "He is 6 foot 2, no, 5 foot 11.",
            "Это стоит тысяча пятьсот, нет, две тысячи.",
            "Бюджет 10 000, нет, 15 000.",
            "Бюджет 10\u{00a0}000, нет, 15\u{00a0}000.",
            "Это займёт час тридцать, нет, два часа.",
            // What is left would name another day, or no day.
            "Let's meet the day after tomorrow, no, Friday.",
            "He called the day before yesterday, no, Monday.",
            "Let's meet the day after tomorrow, no, on Friday.",
            "Начнём с понедельника, нет, завтра.",
            "Сдадим к понедельнику, нет, завтра.",
            // An apology, or a day that is taken.
            "We are closed on Sunday, sorry, Monday at nine we open again.",
            "I'm busy on Monday, sorry, Tuesday I can do.",
            "Я занят в понедельник, извини, во вторник смогу.",
            "Мы закрыты в воскресенье, извините, в понедельник открываемся в девять.",
            "Вряд ли в понедельник, нет, во вторник.",
            // The second opens its own clause, or joins the first.
            "Let's do Monday, no, Tuesday I'm busy.",
            "I work on Saturday, actually Sunday too.",
            "Давай в понедельник, нет, во вторник я занят.",
            "Давай в понедельник, нет, во вторник у меня врач.",
            // More exact, not another: the words before the first would become false.
            "We have over 200, actually 230 users.",
            "It took less than 10, actually 7 minutes.",
            "Пришло почти 100, точнее 97 человек.",
            "Уложимся меньше чем в 10, точнее в 7 минут.",
            // "То есть" that explains.
            "Нужно сдать до пятницы, то есть в четверг.",
            "На следующий день после вторника, то есть в среду.",
            // Words that also give an order.
            "If the font size is 12, make that 14.",
            "If the value is 0, make that 1.",
            "Press 1, wait, 5 seconds, then press 2.",
            "Нажми 1, подожди, 5 секунд, потом нажми 2.",
            // A "not" said again.
            "Not five, no, not six.",
            "No meetings Monday, no, no meetings Tuesday.",
            "Не в пятницу, нет, не в субботу.",
            "Не пять, нет, не шесть, а семь.",
            // An answer to each.
            "Question one, no, question two, no, question three, no.",
            "Monday, no, Tuesday, no, Wednesday, maybe.",
            "Вопрос 1, нет, вопрос 2, нет, вопрос 3, нет.",
            "Понедельник, нет, вторник, нет, среда, возможно.",
            // "Точнее" that compares.
            "GPT 5 точнее 4.",
            "Метод 2 точнее 1.",
            // A keycap is a picture, not a digit.
            "5\u{fe0f}\u{20e3}, no, 6\u{fe0f}\u{20e3}.",
        ] {
            assert_eq!(apply(said), said);
        }
    }

    #[test]
    fn one_whole_value_for_another_still_goes() {
        for (said, meant) in [
            ("Let's meet from 3 to 5, no, 6.", "Let's meet from 3 to 6."),
            (
                "From Monday to Wednesday, no, to Thursday.",
                "From Monday to Thursday.",
            ),
            (
                "We had one hundred and twenty, no, one hundred and thirty.",
                "We had one hundred and thirty.",
            ),
            ("It costs 100, no, 50 dollars.", "It costs 50 dollars."),
            ("I need 15, no, 9 chairs.", "I need 9 chairs."),
            (
                "Invite twenty-five, no, thirty people.",
                "Invite thirty people.",
            ),
            ("Meet me at 5:30, no, 6.", "Meet me at 6."),
            ("On May 5, no, 6.", "On May 6."),
            ("On the 15th, no, the 9th.", "On the 9th."),
            ("Come at around 5, no, 6.", "Come at around 6."),
            (
                "Two thousand five hundred, no, three thousand.",
                "Three thousand.",
            ),
            (
                "С понедельника по среду, нет, по четверг.",
                "С понедельника по четверг.",
            ),
            (
                "Созвонимся завтра, нет, в четверг.",
                "Созвонимся в четверг.",
            ),
            (
                "Счёт на сто пятьдесят, нет, двести рублей.",
                "Счёт на двести рублей.",
            ),
            (
                "Это займёт час тридцать, нет, час сорок.",
                "Это займёт час сорок.",
            ),
            ("5 мая, нет, июня.", "5 июня."),
            (
                "Пригласи двадцать пять, нет, тридцать человек.",
                "Пригласи тридцать человек.",
            ),
        ] {
            assert_eq!(apply(said), meant);
        }
    }

    #[test]
    fn math_in_an_earlier_sentence_cannot_block_a_correction() {
        let pipeline = crate::TextPipeline::default();
        assert_eq!(
            pipeline.process("Divide evenly. Arrive by 5, no, 6.").text,
            "Divide evenly. Arrive by 6."
        );
        assert_eq!(
            pipeline
                .process("Раздели поровну. Встреча на 5, нет, 6.")
                .text,
            "Раздели поровну. Встреча на 6."
        );
    }

    #[test]
    fn changing_a_number_keeps_only_the_correction() {
        let pipeline = crate::TextPipeline::default();
        for change in [
            "Поменяй",
            "Исправь",
            "Замените",
            "Заменить",
            "Поменяй цену",
            "Перенесите пункт",
            "Переставьте задачу",
            "Изменить значение",
        ] {
            assert_eq!(
                pipeline
                    .process(&format!("{change} 12 на 15, нет, 16."))
                    .text,
                format!("{change} 12 на 16.")
            );
        }
        assert_eq!(
            pipeline.process("Divide the bill by 3, no, 4.").text,
            "Divide the bill by 4."
        );
        for sum in [
            "Умножьте 12 на 15, нет, 180.",
            "Сколько будет 6 на 8, ой, 48.",
            "Раздели 12 на 3, нет, 4.",
        ] {
            assert_eq!(pipeline.process(sum).text, sum);
        }
    }

    #[test]
    fn moving_an_appointment_is_not_multiplication() {
        for (said, meant) in [
            (
                "Перенеси встречу в 12 на 5, нет, 6.",
                "Перенеси встречу в 12 на 6.",
            ),
            (
                "Переставь задачу 12 на 5, нет, 6.",
                "Переставь задачу 12 на 6.",
            ),
            ("Замени 12 на 5, нет, 6.", "Замени 12 на 6."),
            ("Переставь 12 на 5, нет, 6.", "Переставь 12 на 6."),
            ("Подели счёт на 3, нет, 4.", "Подели счёт на 4."),
        ] {
            assert_eq!(apply(said), meant);
        }
    }

    #[test]
    fn a_sum_and_what_it_comes_to_both_stay() {
        for said in [
            "0,08 умножу на 20. Нет, 1,6.",
            "48 плюс 12, нет, 60.",
            "6 на 8, ой, 48.",
            "It is 5 times 3, sorry, 15.",
            "100 divided by 4, sorry, 25.",
        ] {
            assert_eq!(apply(said), said);
        }
        for (said, meant) in [
            (
                "Перенеси звонок с 3 на 5, нет, 6.",
                "Перенеси звонок с 3 на 6.",
            ),
            ("Перенеси дела на 5, нет, 6.", "Перенеси дела на 6."),
            ("Умножь на 6, нет, на 7.", "Умножь на 7."),
            (
                "Скидка минус 5, ой, 10 процентов.",
                "Скидка минус 10 процентов.",
            ),
        ] {
            assert_eq!(apply(said), meant);
        }
    }
}
