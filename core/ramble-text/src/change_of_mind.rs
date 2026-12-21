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
//!   "$200, no, 300", "5 p.m., no, 6", "twenty-five, no, six";
//! - "that is" may be an explanation: "on Friday, that is, tomorrow";
//! - the second value opens a sentence of its own: "he likes Monday, no,
//!   Tuesday is better".

use crate::clean::{CLOSERS, SENTENCE_ENDING, SPEECH_VERBS, TRAILING_PUNCTUATION};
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
    /// "twenty-five" or 25: a number whose last digit alone can be corrected.
    has_ones: bool,
    /// Below ten, said alone.
    is_ones: bool,
}

impl Value {
    fn plain(kind: Kind, end: usize) -> Self {
        Value {
            kind,
            end,
            unit: false,
            scale: false,
            has_ones: false,
            is_ones: false,
        }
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
    /// It also explains, so the two must be of exactly one kind and never a
    /// number: "в 15, то есть в 3 часа".
    explains: bool,
}

const fn cue(
    words: &'static [&'static str],
    loose: bool,
    bare: bool,
    opens: bool,
    explains: bool,
) -> Cue {
    Cue {
        words,
        loose,
        bare,
        opens,
        explains,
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
    cue(&["make", "that"], true, false, false, false),
    cue(&["no"], false, false, true, false),
    cue(&["sorry"], false, false, true, false),
    cue(&["oops"], false, false, false, false),
    cue(&["wait"], false, false, false, false),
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
    cue(&["подожди"], false, false, false, false),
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
const SCALES: &[&str] = &[
    "hundred",
    "thousand",
    "million",
    "billion",
    "тысяча",
    "тысячи",
    "тысяч",
    "тысячу",
    "миллион",
    "миллиона",
    "миллионов",
    "миллиард",
    "миллиарда",
    "миллиардов",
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
];
const VOTES: &[&str] = &["yes", "yeah", "yep", "yup", "да", "ага", "угу"];
/// Words that make the second value the subject of its own sentence.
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
            word: body.to_lowercase(),
            is_capitalized: body.chars().next().is_some_and(char::is_uppercase),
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
        return is_safe(from, &new, end, tokens).then_some(from..after_cue);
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
        if new.kind == Kind::RelativeDay {
            let dropped = DROPPED_BEFORE_RELATIVE_DAY.contains(&last);
            return Some((new, if dropped { start - 1 } else { start }));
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
        return Some((new, earlier.start));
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
    if old.kind != new.kind && !(is_day(old.kind) && is_day(new.kind) && !cue.explains) {
        return false;
    }
    if cue.explains && !matches!(old.kind, Kind::Weekday | Kind::Month) {
        return false;
    }
    // The same value again corrects nothing.
    let same = tokens[start..=old.end]
        .iter()
        .map(|token| &token.word)
        .eq(tokens[new_start..=new.end].iter().map(|token| &token.word));
    !(same || (old.unit && !new.unit) || (old.scale && !new.scale) || (old.has_ones && new.is_ones))
}

fn is_safe(from: usize, new: &Value, end: usize, tokens: &[Token]) -> bool {
    // A bracket or a quote among them has its pair somewhere else.
    if tokens[from..=new.end]
        .iter()
        .any(|token| token.is_protected || !token.is_plain)
    {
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

    for token in tokens[sentence_start..from].iter().rev() {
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
        if matches!(before.trail.as_str(), "" | ":") && SPEECH_VERBS.contains(&before.word.as_str())
        {
            return false;
        }
        if tokens[new.end].trail.is_empty()
            && tokens
                .get(new.end + 1)
                .is_some_and(|token| VERBS_AFTER_VALUE.contains(&token.word.as_str()))
        {
            return false;
        }
    }
    true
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
        return Some(Value::plain(Kind::Ordinal, index));
    }
    number(index, tokens)
}

fn number(index: usize, tokens: &[Token]) -> Option<Value> {
    let mut result = Value::plain(Kind::Number, index);
    let mut end = index;
    if let Some((plain, unit)) = digits(&tokens[index].word) {
        result.unit = unit;
        result.has_ones = plain.is_some_and(|plain| plain > 20 && plain % 10 != 0);
        result.is_ones = plain.is_some_and(|plain| plain < 10);
    } else {
        let mut words = 0;
        let mut last = "";
        while end < tokens.len() && is_number_word(&tokens[end].word) {
            last = tokens[end].word.as_str();
            words += last.split('-').count();
            result.scale |= SCALES.contains(&last);
            end += 1;
            if !tokens[end - 1].trail.is_empty() {
                break;
            }
        }
        if words == 0 || (SCALES.contains(&tokens[index].word.as_str()) && words != 1) {
            return None;
        }
        end -= 1;
        let is_ones = last
            .split('-')
            .next_back()
            .is_some_and(|part| ONES.contains(&part));
        result.is_ones = words == 1 && is_ones;
        result.has_ones = words > 1 && is_ones;
    }
    let next_is = |end: usize, list: &[&str]| {
        tokens[end].trail.is_empty()
            && tokens
                .get(end + 1)
                .is_some_and(|token| list.contains(&token.word.as_str()))
    };
    if next_is(end, SCALES) {
        end += 1;
        result.scale = true;
    }
    if next_is(end, UNITS) {
        end += 1;
        result.unit = true;
    }
    result.end = end;
    result.is_ones &= !result.scale;
    Some(result)
}

fn is_number_word(word: &str) -> bool {
    !word.is_empty()
        && word.split('-').all(|part| {
            [ONES, TEENS, TENS, SCALES]
                .iter()
                .any(|list| list.contains(&part))
        })
}

/// "200", "$300", "5:30", "20%", "1,500": the plain number, when it is one,
/// and whether it carries a sign.
fn digits(word: &str) -> Option<(Option<i64>, bool)> {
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
    reads.then(|| {
        let plain = body
            .chars()
            .all(is_digit)
            .then(|| body.parse().ok())
            .flatten();
        (plain, unit)
    })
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
}
