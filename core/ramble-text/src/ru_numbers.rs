//! Writes a Russian number said in words the way it is written: in digits.
//!
//! Ported from `RussianNumbers.swift`, which is the specification and explains
//! each rule. In short: ten and above in digits in any case ("сорок пять
//! стульев" → "45 стульев"), a round number keeping its one scale word
//! ("пятнадцать тысяч" → "15 тысяч"); below ten only with a unit, money or a
//! percent, or tied to a number that became digits; times after a preposition
//! ("в 14:30", "в 9 утра"); dates and years ("25 декабря", "12 числа", "в
//! 1991 году"); decimals said as decimals ("3,14", "2,5 миллиона", "1,5%",
//! "36,6", "3,5", "версия 2.0"); ranges ("10–15 минут") and codes ("123 456",
//! "4729"); other ordinals from eleven on with the ending said ("на 42-м
//! этаже", "19-й версии", "25-го", "в 90-х", "2000-е", "20-е числа"), a
//! century in Roman numerals, with every ordinal in its list ("в XXI веке",
//! "XI, XII и XIII века"); a sign before a number ("-10 градусов", "от -5 до
//! +10"), not after one ("15 минус 13"). Ordinals below eleven, "в сотый
//! раз", a name ("Людовик Четырнадцатый", "при Людовике четырнадцатом"), a
//! lone scale word ("тысячи людей"), "сорока" the bird, "сто раз", and
//! Ukrainian or Bulgarian text (`cyrillic`) stay as said.

use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

use crate::written::{Piece, Pieces};

/// Write every Russian number said in words in `text` in digits.
pub fn write(text: &str) -> String {
    if crate::cyrillic::is_not_russian(text) {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    if !pieces.items.iter().any(|piece| {
        !piece.locked && {
            let word = piece.word();
            is_number_word(&word) || PERCENT_WORDS.contains(&word.as_str()) || sign(&word).is_some()
        }
    }) {
        return text.to_string();
    }
    let mut replacements = Reader {
        items: &pieces.items,
    }
    .replacements();
    let replaced = !replacements.is_empty();
    replacements.sort_by_key(|replacement| std::cmp::Reverse(replacement.start));
    for replacement in replacements {
        let (start, end) = (replacement.start as usize, replacement.end as usize);
        let tail = pieces.items[end].tail().to_string();
        pieces.items[start].text = replacement.text + &tail;
        if end > start {
            pieces.items.drain(start + 1..=end);
        }
    }
    let signed = write_signs(&mut pieces.items);
    if !replaced && !signed {
        return text.to_string();
    }
    pieces.rendered()
}

// Signs

fn sign(word: &str) -> Option<&'static str> {
    match word {
        "минус" => Some("-"),
        "плюс" => Some("+"),
        _ => None,
    }
}

/// "минус 10 градусов" is "-10 градусов", "плюс 5" is "+5". After a number
/// it is arithmetic ("15 минус 3") and stays a word.
fn write_signs(items: &mut Vec<Piece>) -> bool {
    let mut changed = false;
    let mut index = 0;
    while index + 1 < items.len() {
        let piece = &items[index];
        let next = &items[index + 1];
        let after_number = index > 0 && {
            let before = &items[index - 1];
            ends_in_number(before) || sign(&before.word()).is_some()
        };
        if let Some(sign) = sign(&piece.word()).filter(|_| {
            !piece.locked
                && piece.tail().is_empty()
                && !next.locked
                && (is_plain_number(next.core()) || is_phone(next.core()))
                && !after_number
        }) {
            let text = format!("{sign}{}", next.text);
            items[index].text = text;
            items.remove(index + 1);
            changed = true;
        }
        index += 1;
    }
    changed
}

/// "15", "пятнадцать", "100 тысяч": after one, a sign is arithmetic.
fn ends_in_number(piece: &Piece) -> bool {
    let core = piece.core();
    let last = core.rsplit(' ').next().unwrap_or(core);
    is_plain_number(last) || is_number_word(&last.to_lowercase())
}

/// A number as written: "10", "3,5", "1.5", "20%".
fn is_plain_number(core: &str) -> bool {
    let number = core.strip_suffix('%').unwrap_or(core);
    number.chars().next().is_some_and(|c| c.is_ascii_digit())
        && number.chars().last().is_some_and(|c| c.is_ascii_digit())
        && number
            .chars()
            .all(|c| c.is_ascii_digit() || c == ',' || c == '.')
}

/// "7 912 345 67 89", "7-812-321-4560".
fn is_phone(core: &str) -> bool {
    core.starts_with(|c: char| c.is_ascii_digit())
        && core.ends_with(|c: char| c.is_ascii_digit())
        && core
            .chars()
            .all(|c| c.is_ascii_digit() || matches!(c, ' ' | '-'))
        && core.chars().filter(char::is_ascii_digit).count() >= 10
}

// Words

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Kind {
    Zero,
    Unit,
    Teen,
    Tens,
    Hundred,
    Scale,
}

#[derive(Clone, Copy, Debug)]
struct Word {
    value: i64,
    kind: Kind,
    ordinal: bool,
}

pub(crate) fn is_number_word(word: &str) -> bool {
    cardinals().contains_key(word) || ordinal(word).is_some() || HALVES.contains(&word)
}

fn look_up(word: &str) -> Option<Word> {
    if let Some(cardinal) = cardinals().get(word) {
        return Some(*cardinal);
    }
    ordinal(word).map(|value| Word {
        value,
        kind: kind_of(value),
        ordinal: true,
    })
}

fn kind_of(value: i64) -> Kind {
    match value {
        0 => Kind::Zero,
        1..=9 => Kind::Unit,
        10..=19 => Kind::Teen,
        20..=99 => Kind::Tens,
        100..=999 => Kind::Hundred,
        _ => Kind::Scale,
    }
}

/// Every case of every cardinal number word.
#[rustfmt::skip]
const CARDINAL_FORMS: &[(i64, &[&str])] = &[
    (0, &[
        "ноль", "нуль", "ноля", "нуля", "нолю", "нулю", "нолём", "нолем", "нулём", "нулем", "ноле",
        "нуле",
    ]),
    (1, &[
        "один", "одна", "одно", "одни", "одного", "одной", "одному", "одним", "одном", "одну",
        "одною", "одних", "одними",
    ]),
    (2, &["два", "две", "двух", "двум", "двумя"]),
    (3, &["три", "трёх", "трех", "трём", "трем", "тремя"]),
    (4, &["четыре", "четырёх", "четырех", "четырём", "четырем", "четырьмя"]),
    (5, &["пять", "пяти", "пятью"]),
    (6, &["шесть", "шести", "шестью"]),
    (7, &["семь", "семи", "семью"]),
    (8, &["восемь", "восьми", "восемью", "восьмью"]),
    (9, &["девять", "девяти", "девятью"]),
    (10, &["десять", "десяти", "десятью"]),
    (11, &["одиннадцать", "одиннадцати", "одиннадцатью"]),
    (12, &["двенадцать", "двенадцати", "двенадцатью"]),
    (13, &["тринадцать", "тринадцати", "тринадцатью"]),
    (14, &["четырнадцать", "четырнадцати", "четырнадцатью"]),
    (15, &["пятнадцать", "пятнадцати", "пятнадцатью"]),
    (16, &["шестнадцать", "шестнадцати", "шестнадцатью"]),
    (17, &["семнадцать", "семнадцати", "семнадцатью"]),
    (18, &["восемнадцать", "восемнадцати", "восемнадцатью"]),
    (19, &["девятнадцать", "девятнадцати", "девятнадцатью"]),
    (20, &["двадцать", "двадцати", "двадцатью"]),
    (30, &["тридцать", "тридцати", "тридцатью"]),
    (40, &["сорок", "сорока"]),
    (50, &["пятьдесят", "пятидесяти", "пятьюдесятью"]),
    (60, &["шестьдесят", "шестидесяти", "шестьюдесятью"]),
    (70, &["семьдесят", "семидесяти", "семьюдесятью"]),
    (80, &["восемьдесят", "восьмидесяти", "восемьюдесятью", "восьмьюдесятью"]),
    (90, &["девяносто", "девяноста"]),
    (100, &["сто", "ста"]),
    (200, &["двести", "двухсот", "двумстам", "двумястами", "двухстах"]),
    (300, &[
        "триста", "трёхсот", "трехсот", "трёмстам", "тремстам", "тремястами", "трёхстах",
        "трехстах",
    ]),
    (400, &[
        "четыреста", "четырёхсот", "четырехсот", "четырёмстам", "четыремстам", "четырьмястами",
        "четырёхстах", "четырехстах",
    ]),
    (500, &["пятьсот", "пятисот", "пятистам", "пятьюстами", "пятистах"]),
    (600, &["шестьсот", "шестисот", "шестистам", "шестьюстами", "шестистах"]),
    (700, &["семьсот", "семисот", "семистам", "семьюстами", "семистах"]),
    (800, &["восемьсот", "восьмисот", "восьмистам", "восемьюстами", "восьмьюстами", "восьмистах"]),
    (900, &["девятьсот", "девятисот", "девятистам", "девятьюстами", "девятистах"]),
    (1_000, &[
        "тысяча", "тысячи", "тысяче", "тысячу", "тысячей", "тысячею", "тысяч", "тысячам",
        "тысячами", "тысячах",
    ]),
    (1_000_000, &[
        "миллион", "миллиона", "миллиону", "миллионом", "миллионе", "миллионы", "миллионов",
        "миллионам", "миллионами", "миллионах",
    ]),
    (1_000_000_000, &[
        "миллиард", "миллиарда", "миллиарду", "миллиардом", "миллиарде", "миллиарды", "миллиардов",
        "миллиардам", "миллиардами", "миллиардах",
    ]),
];

fn cardinals() -> &'static HashMap<&'static str, Word> {
    static TABLE: OnceLock<HashMap<&'static str, Word>> = OnceLock::new();
    TABLE.get_or_init(|| {
        let mut table = HashMap::new();
        for &(value, words) in CARDINAL_FORMS {
            for &word in words {
                table.insert(
                    word,
                    Word {
                        value,
                        kind: kind_of(value),
                        ordinal: false,
                    },
                );
            }
        }
        table
    })
}

/// Ordinal stems; an ordinal is a stem and an adjective ending.
#[rustfmt::skip]
const ORDINAL_STEMS: &[(&str, i64)] = &[
    ("перв", 1), ("втор", 2), ("четвёрт", 4), ("четверт", 4), ("пят", 5), ("шест", 6),
    ("седьм", 7), ("восьм", 8), ("девят", 9), ("десят", 10), ("одиннадцат", 11), ("двенадцат", 12),
    ("тринадцат", 13), ("четырнадцат", 14), ("пятнадцат", 15), ("шестнадцат", 16),
    ("семнадцат", 17), ("восемнадцат", 18), ("девятнадцат", 19), ("двадцат", 20), ("тридцат", 30),
    ("сороков", 40), ("пятидесят", 50), ("шестидесят", 60), ("семидесят", 70), ("восьмидесят", 80),
    ("девяност", 90), ("сот", 100), ("двухсот", 200), ("трёхсот", 300), ("трехсот", 300),
    ("четырёхсот", 400), ("четырехсот", 400), ("пятисот", 500), ("шестисот", 600),
    ("семисот", 700), ("восьмисот", 800), ("девятисот", 900), ("тысячн", 1_000),
    ("двухтысячн", 2_000),
];

/// Singular endings only: a day and a year are one of something, and the
/// plural "сотых" and "десятых" are fractions.
#[rustfmt::skip]
const ORDINAL_ENDINGS: &[&str] = &["ый", "ой", "ого", "ому", "ым", "ом", "ая", "ую", "ое"];

#[rustfmt::skip]
const THIRD_FORMS: &[&str] = &[
    "третий", "третьего", "третьему", "третьим", "третьем", "третья", "третьей", "третью",
    "третье",
];

/// Plural endings, read only for the decades ("девяностые", "в двадцатых")
/// and the two thousands, since "десятых" and "сотых" are fractions.
const PLURAL_ENDINGS: &[&str] = &["ые", "ых", "ым", "ыми"];

/// The plural endings that only a decade has; "двадцатым" is also one day.
const DECADE_ENDINGS: &[&str] = &["ые", "ых", "ыми"];

fn ordinal(word: &str) -> Option<i64> {
    if THIRD_FORMS.contains(&word) {
        return Some(3);
    }
    ORDINAL_STEMS.iter().find_map(|&(stem, value)| {
        let ending = word.strip_prefix(stem)?;
        let plural =
            PLURAL_ENDINGS.contains(&ending) && ((20..=90).contains(&value) || value == 2_000);
        (ORDINAL_ENDINGS.contains(&ending) || plural).then_some(value)
    })
}

/// The ending written after an ordinal's digits, from the ending said:
/// "втором" is "-м", "двадцать пятого" is "-го", "девятнадцатой" is "-й".
#[rustfmt::skip]
fn ordinal_suffix(word: &str) -> Option<&'static str> {
    const ENDINGS: &[(&str, &str)] = &[
        ("ого", "го"), ("его", "го"), ("ому", "му"), ("ему", "му"), ("ыми", "ми"), ("ими", "ми"),
        ("ый", "й"), ("ий", "й"), ("ой", "й"), ("ей", "й"), ("ым", "м"), ("им", "м"), ("ом", "м"),
        ("ем", "м"), ("ая", "я"), ("яя", "я"), ("ья", "я"), ("ую", "ю"), ("юю", "ю"), ("ью", "ю"),
        ("ое", "е"), ("ее", "е"), ("ье", "е"), ("ые", "е"), ("ие", "е"), ("ых", "х"), ("их", "х"),
    ];
    ENDINGS
        .iter()
        .find(|(said, _)| word.ends_with(said))
        .map(|&(_, written)| written)
}

/// What a Roman numeral counts in Russian: "в XXI веке", "II тысячелетие".
#[rustfmt::skip]
const CENTURY_WORDS: &[&str] = &[
    "век", "века", "веку", "веком", "веке", "веков", "векам", "веками", "веках", "столетие",
    "столетия", "столетию", "столетием", "столетии", "тысячелетие", "тысячелетия", "тысячелетию",
    "тысячелетием", "тысячелетии",
];

fn roman(value: i64) -> String {
    let mut rest = value;
    let mut result = String::new();
    for (amount, letters) in [(10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
        while rest >= amount {
            result.push_str(letters);
            rest -= amount;
        }
    }
    result
}

/// "полтора часа", "полторы тысячи", "полутора процентов".
#[rustfmt::skip]
const HALVES: &[&str] = &["полтора", "полторы", "полутора"];

#[rustfmt::skip]
const PERCENT_WORDS: &[&str] = &[
    "процент", "процента", "проценту", "процентом", "проценте", "проценты", "процентов",
    "процентам", "процентами", "процентах",
];

/// Units and money: a number below ten is written in digits before them.
fn unit_words() -> &'static HashSet<String> {
    static WORDS: OnceLock<HashSet<String>> = OnceLock::new();
    WORDS.get_or_init(|| {
        let mut words: HashSet<String> = [
            "рубль",
            "рубля",
            "рублю",
            "рублём",
            "рублем",
            "рубле",
            "рубли",
            "рублей",
            "рублям",
            "рублями",
            "рублях",
            "евро",
            "копейка",
            "копейки",
            "копейке",
            "копейку",
            "копейкой",
            "копеек",
            "копейкам",
            "копейками",
            "копейках",
            "тонна",
            "тонны",
            "тонне",
            "тонну",
            "тонной",
            "тонн",
            "тоннам",
            "тоннами",
            "тоннах",
            "штука",
            "штуки",
            "штуке",
            "штуку",
            "штукой",
            "штук",
            "штукам",
            "штуками",
            "штуках",
            "км",
            "кг",
            "см",
            "мм",
            "мл",
            "гб",
            "мб",
            "тб",
            "кб",
            "ггц",
            "мгц",
            "мач",
            "квт",
            "вт",
        ]
        .iter()
        .map(|word| word.to_string())
        .collect();
        let masculine = [
            "метр",
            "километр",
            "сантиметр",
            "миллиметр",
            "килограмм",
            "грамм",
            "литр",
            "миллилитр",
            "градус",
            "байт",
            "килобайт",
            "мегабайт",
            "гигабайт",
            "терабайт",
            "дюйм",
            "доллар",
            "цент",
            "фунт",
            "юань",
            "килобит",
            "мегабит",
            "гигабит",
            "ватт",
            "киловатт",
        ];
        for stem in masculine {
            for ending in ["", "а", "у", "ом", "е", "ы", "ов", "ам", "ами", "ах"] {
                words.insert(format!("{stem}{ending}"));
            }
        }
        // "юаней", "юаня": the stem ends in a soft sign in the other cases.
        for word in [
            "юаня",
            "юаню",
            "юанем",
            "юане",
            "юани",
            "юаней",
            "юаням",
            "юанями",
            "юанях",
        ] {
            words.insert(word.to_string());
        }
        words
    })
}

fn is_unit(word: &str) -> bool {
    unit_words().contains(word)
}

/// Months in the genitive: the only case a date takes after a day.
#[rustfmt::skip]
const MONTHS: &[&str] = &[
    "января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября",
    "октября", "ноября", "декабря",
];

#[rustfmt::skip]
const YEAR_WORDS: &[&str] = &["год", "года", "году", "годом", "годе"];

/// After an hour: "в девять утра". Not "дня", since "на два дня" is a length
/// of time.
#[rustfmt::skip]
const PARTS_OF_DAY: &[&str] = &["утра", "вечера", "ночи"];

/// What has a number for its name: "глава три". The forms with "в" and "на"
/// are left out: "в квартире пять" may count people.
#[rustfmt::skip]
const NUMBERED: &[&str] = &[
    "глава", "главу", "страница", "страницу", "квартира", "квартиру", "подъезд", "корпус", "кабинет", "пункт", "шаг",
    "слайд", "версия", "версию", "вариант", "серия", "серию", "сезон", "палата", "палату", "рисунок", "таблица",
    "таблицу",
];

/// Words a time follows: "в 14:30", "к 9:30", "на 16:00".
#[rustfmt::skip]
const TIME_PREPOSITIONS: &[&str] = &[
    "в", "во", "к", "ко", "до", "после", "около", "на", "с", "со", "по", "от",
];

/// What two numbers in a row count when they are a range, not a time: "на
/// десять пятнадцать минут".
#[rustfmt::skip]
const COUNTED_WORDS: &[&str] = &[
    "минута", "минуты", "минуту", "минут", "минутами", "минутах", "секунда", "секунды", "секунду",
    "секунд", "час", "часа", "часов", "часам", "часами", "день", "дня", "дней", "дням", "днями",
    "неделя", "недели", "недель", "месяц", "месяца", "месяцев", "год", "года", "лет", "раз",
    "раза", "человек", "человека",
];

/// Words that tie two numbers: "от пяти до пятнадцати", "45 из 117".
#[rustfmt::skip]
const CONNECTORS: &[&str] = &["до", "на", "из", "и", "или", "по", "от", "x", "х"];

/// What can stand before an amount: "около сорока", "более сорока".
#[rustfmt::skip]
const AMOUNT_PREPOSITIONS: &[&str] = &[
    "около", "до", "после", "более", "менее", "свыше", "от", "из", "с", "со", "к", "порядка",
    "почти",
];

#[rustfmt::skip]
const WHOLE_WORDS: &[&str] = &["целая", "целой", "целую", "целых", "целыми"];

/// Number words in the nominative, the case of "тридцать шесть и шесть".
#[rustfmt::skip]
const NOMINATIVES: &[&str] = &[
    "один", "одна", "одно", "два", "две", "три", "четыре", "пять", "шесть", "семь", "восемь",
    "девять", "десять", "одиннадцать", "двенадцать", "тринадцать", "четырнадцать", "пятнадцать",
    "шестнадцать", "семнадцать", "восемнадцать", "девятнадцать", "двадцать", "тридцать", "сорок",
    "пятьдесят", "шестьдесят", "семьдесят", "восемьдесят", "девяносто", "сто", "двести", "триста",
    "четыреста", "пятьсот", "шестьсот", "семьсот", "восемьсот", "девятьсот",
];

/// The fraction word after "целых", and how many digits it stands for.
fn fraction_digits(word: &str) -> Option<usize> {
    [("десят", 1), ("сот", 2), ("тысячн", 3)]
        .iter()
        .find_map(|&(stem, digits)| {
            word.strip_prefix(stem)
                .filter(|ending| ["ая", "ой", "ую", "ых", "ыми"].contains(ending))
                .map(|_| digits)
        })
}

#[rustfmt::skip]
/// Names a version stands right after: "питон три двенадцать".
const VERSIONED_NAMES: &[&str] = &[
    "питон", "питона", "питоне", "пайтон", "пайтона", "пайтоне", "python", "нода", "ноду", "ноды", "node", "версия",
    "версии", "версию", "java", "джава", "ios", "macos", "postgres", "постгрес", "gpt",
];

const PORT_WORDS: &[&str] = &["порт", "порту", "порта", "портом", "порте", "port"];

const VERSION_WORDS: &[&str] = &["версия", "версии", "версию", "версией", "версий", "версиям"];

fn is_in(list: &[&str], word: Option<&str>) -> bool {
    word.is_some_and(|word| list.contains(&word))
}

// Writing digits

/// "2543", and from five digits on grouped by a space as the recognizer
/// writes them: "15 000", "1 200 000".
fn digits(value: i64) -> String {
    let plain = value.to_string();
    if plain.len() < 5 {
        return plain;
    }
    let mut groups: Vec<&str> = Vec::new();
    let mut end = plain.len();
    while end > 3 {
        groups.insert(0, &plain[end - 3..end]);
        end -= 3;
    }
    groups.insert(0, &plain[..end]);
    groups.join(" ")
}

// Reading

#[derive(Clone, Debug)]
struct Replacement {
    start: isize,
    end: isize,
    text: String,
}

/// One number said in words: the pieces it spans and what it adds up to.
#[derive(Clone, Copy, Debug)]
struct Group {
    start: isize,
    end: isize,
    value: i64,
    ordinal: bool,
    scales: usize,
    /// The last word is the only scale word, after a multiplier: "пятнадцать
    /// тысяч". Such a number keeps its scale word.
    round_scale: bool,
    /// A scale word with nothing before it in the group: "тысяча двести".
    bare_scale_start: bool,
    words: usize,
}

struct Reader<'a> {
    items: &'a [Piece],
}

impl Reader<'_> {
    fn count(&self) -> isize {
        self.items.len() as isize
    }

    fn piece(&self, index: isize) -> Option<&Piece> {
        usize::try_from(index)
            .ok()
            .and_then(|index| self.items.get(index))
    }

    fn word(&self, index: isize) -> Option<String> {
        self.piece(index)
            .filter(|piece| !piece.locked)
            .map(Piece::word)
    }

    /// No punctuation closes the piece, so the words after it belong to the
    /// same phrase.
    fn is_open(&self, index: isize) -> bool {
        self.piece(index)
            .is_some_and(|piece| piece.tail().is_empty())
    }

    fn core(&self, index: isize) -> String {
        self.piece(index)
            .map(|piece| piece.core().to_string())
            .unwrap_or_default()
    }

    // Groups

    fn groups(&self) -> Vec<Group> {
        let mut found = Vec::new();
        let mut index = 0;
        while index < self.count() {
            if let Some(group) = self.group(index) {
                index = group.end + 1;
                found.push(group);
            } else {
                index += 1;
            }
        }
        found
    }

    /// The longest number that starts at `start`.
    fn group(&self, start: isize) -> Option<Group> {
        let mut total = 0;
        let mut block = 0;
        let (mut has_hundred, mut has_tens, mut has_teen, mut has_unit) =
            (false, false, false, false);
        let mut last_scale = i64::MAX;
        let mut scales = 0;
        let mut bare_scale_start = false;
        let mut ordinal = false;
        let mut end = start - 1;
        let mut index = start;
        let mut last_was_scale = false;
        while let Some(found) = self.word(index).and_then(|word| look_up(&word)) {
            let block_empty = !(has_hundred || has_tens || has_teen || has_unit);
            let group_empty = index == start;
            let accepted = match found.kind {
                Kind::Zero => group_empty,
                Kind::Hundred => block_empty,
                Kind::Tens | Kind::Teen => !(has_tens || has_teen || has_unit),
                Kind::Unit => !(has_teen || has_unit),
                Kind::Scale => found.value < last_scale && (!block_empty || group_empty),
            };
            if !accepted {
                break;
            }
            match found.kind {
                Kind::Zero => {}
                Kind::Hundred => {
                    has_hundred = true;
                    block += found.value;
                }
                Kind::Tens => {
                    has_tens = true;
                    block += found.value;
                }
                Kind::Teen => {
                    has_teen = true;
                    block += found.value;
                }
                Kind::Unit => {
                    has_unit = true;
                    block += found.value;
                }
                Kind::Scale => {
                    if group_empty {
                        bare_scale_start = true;
                    }
                    total += block.max(1) * found.value;
                    block = 0;
                    (has_hundred, has_tens, has_teen, has_unit) = (false, false, false, false);
                    last_scale = found.value;
                    scales += 1;
                }
            }
            last_was_scale = found.kind == Kind::Scale;
            end = index;
            if found.ordinal || found.kind == Kind::Zero || !self.is_open(index) {
                ordinal = found.ordinal;
                break;
            }
            index += 1;
        }
        if end < start {
            return None;
        }
        Some(Group {
            start,
            end,
            value: total + block,
            ordinal,
            scales,
            round_scale: last_was_scale && scales == 1 && !bare_scale_start && !ordinal,
            bare_scale_start,
            words: (end - start + 1) as usize,
        })
    }

    // Decisions

    fn replacements(&self) -> Vec<Replacement> {
        let found = self.groups();
        // Keyed by group index.
        let mut decided: HashMap<usize, Replacement> = HashMap::new();
        let mut used: HashSet<usize> = HashSet::new();

        // Phone numbers and dates, whose parts a pause may part.
        for index in 0..found.len() {
            let Some((last, replacement)) = self
                .phone(&found, index)
                .or_else(|| self.short_date(&found, index))
            else {
                continue;
            };
            if used.contains(&index) {
                continue;
            }
            decided.insert(index, replacement);
            used.extend(index..=last);
        }

        // Runs of numbers with nothing between them: a time, a range, a code.
        let mut run_start = 0;
        while run_start < found.len() {
            if used.contains(&run_start) {
                run_start += 1;
                continue;
            }
            let mut run_end = run_start;
            while run_end + 1 < found.len()
                && !used.contains(&(run_end + 1))
                && found[run_end + 1].start == found[run_end].end + 1
                && self.is_open(found[run_end].end)
            {
                run_end += 1;
            }
            if run_end > run_start {
                if let Some(replacement) = self.read_run(&found[run_start..=run_end]) {
                    decided.insert(run_start, replacement);
                }
                // Two numbers that are none of these stay as they were said.
                used.extend(run_start..=run_end);
            }
            run_start = run_end + 1;
        }

        // Dates first, so a range of dates can follow them. "двадцатые числа"
        // is a decade of days, not a date.
        for (index, group) in found.iter().enumerate() {
            if used.contains(&index)
                || !group.ordinal
                || self.is_decade(group)
                || !self.is_open(group.end)
            {
                continue;
            }
            let Some(next) = self.word(group.end + 1) else {
                continue;
            };
            let date = (MONTHS.contains(&next.as_str()) || next == "числа")
                && (1..=31).contains(&group.value);
            let year = YEAR_WORDS.contains(&next.as_str()) && (1000..=2199).contains(&group.value);
            if date || year {
                decided.insert(index, self.literal(group, group.value.to_string()));
                used.insert(index);
            }
        }
        // "с пятнадцатого по тридцатое июля": the first day of a range.
        for (index, group) in found.iter().enumerate() {
            if used.contains(&index) || !group.ordinal || self.is_decade(group) {
                continue;
            }
            let ties = (1..=31).contains(&group.value)
                && self.is_open(group.end)
                && index + 1 < found.len()
                && is_in(
                    &["по", "до", "и", "или"],
                    self.word(group.end + 1).as_deref(),
                )
                && self.is_open(group.end + 1)
                && found[index + 1].start == group.end + 2
                && decided.contains_key(&(index + 1))
                && found[index + 1].ordinal;
            if ties {
                decided.insert(index, self.literal(group, group.value.to_string()));
                used.insert(index);
            }
        }

        // A century, and every ordinal in a list that ends in one:
        // "одиннадцатый, двенадцатый и тринадцатый века".
        let mut centuries: HashSet<usize> = HashSet::new();
        for (index, group) in found.iter().enumerate().rev() {
            if !group.ordinal || !(1..=30).contains(&group.value) {
                continue;
            }
            if self.is_open(group.end) && is_in(CENTURY_WORDS, self.word(group.end + 1).as_deref())
            {
                centuries.insert(index);
            } else if centuries.contains(&(index + 1)) {
                let following = &found[index + 1];
                let comma = self
                    .piece(group.end)
                    .is_some_and(|piece| piece.tail() == ",")
                    && following.start == group.end + 1;
                let joined = self.is_open(group.end)
                    && self.is_open(group.end + 1)
                    && following.start == group.end + 2
                    && is_in(
                        &["и", "или", "по", "до"],
                        self.word(group.end + 1).as_deref(),
                    );
                if comma || joined {
                    centuries.insert(index);
                }
            }
        }
        // Any other ordinal from eleven on, and a century.
        for (index, group) in found.iter().enumerate() {
            if used.contains(&index) || !group.ordinal {
                continue;
            }
            if let Some(text) = self.ordinal_text(group, centuries.contains(&index)) {
                decided.insert(index, self.literal(group, text));
                used.insert(index);
            }
        }

        // A number read as part of the one before it ("и шесть" in "тридцать
        // шесть и шесть") is not read again on its own.
        fn covered(decided: &HashMap<usize, Replacement>, group: &Group) -> bool {
            decided
                .values()
                .any(|replacement| replacement.start <= group.start && group.end <= replacement.end)
        }
        for (index, group) in found.iter().enumerate() {
            if used.contains(&index) || group.ordinal || covered(&decided, group) {
                continue;
            }
            if let Some(replacement) = self.read_one(group, index, &found) {
                decided.insert(index, replacement);
            }
        }

        // A small number tied to one written in digits: "от пяти до 15".
        let mut changed = true;
        while changed {
            changed = false;
            for (index, group) in found.iter().enumerate() {
                if decided.contains_key(&index)
                    || used.contains(&index)
                    || group.ordinal
                    || group.scales != 0
                    || !(0..=9).contains(&group.value)
                    || group.value == 1
                    || covered(&decided, group)
                {
                    continue;
                }
                let before = index > 0
                    && decided.contains_key(&(index - 1))
                    && self.joins(found[index - 1].end, group.start);
                let after = index + 1 < found.len()
                    && decided.contains_key(&(index + 1))
                    && self.joins(group.end, found[index + 1].start);
                if before || after {
                    decided.insert(index, self.plain(group));
                    changed = true;
                }
            }
        }

        let mut result: Vec<Replacement> = decided.into_values().collect();
        fn overlaps(result: &[Replacement], start: isize, end: isize) -> bool {
            result
                .iter()
                .any(|replacement| replacement.start <= end && start <= replacement.end)
        }
        // "полтора процента", "полторы тысячи", "полтора километра".
        for index in 0..self.count() {
            let Some(word) = self.word(index) else {
                continue;
            };
            if !HALVES.contains(&word.as_str()) || !self.is_open(index) {
                continue;
            }
            let Some(next) = self.word(index + 1) else {
                continue;
            };
            if overlaps(&result, index, index + 1) {
                continue;
            }
            if PERCENT_WORDS.contains(&next.as_str()) {
                result.push(Replacement {
                    start: index,
                    end: index + 1,
                    text: "1,5%".to_string(),
                });
            } else if cardinals()
                .get(next.as_str())
                .is_some_and(|scale| scale.kind == Kind::Scale)
            {
                result.push(Replacement {
                    start: index,
                    end: index + 1,
                    text: format!("1,5 {}", self.core(index + 1)),
                });
            } else if is_unit(&next) {
                result.push(Replacement {
                    start: index,
                    end: index,
                    text: "1,5".to_string(),
                });
            }
        }
        // A number the recognizer already wrote, before a percent word.
        for index in 0..self.count() {
            let Some(piece) = self.piece(index) else {
                continue;
            };
            if piece.locked
                || !self.is_open(index)
                || !is_in(PERCENT_WORDS, self.word(index + 1).as_deref())
                || overlaps(&result, index, index + 1)
            {
                continue;
            }
            let core = piece.core();
            let numeric = !core.is_empty()
                && core
                    .chars()
                    .all(|c| c.is_ascii_digit() || c == ',' || c == '.')
                && core.chars().next().is_some_and(|c| c.is_ascii_digit())
                && core.chars().last().is_some_and(|c| c.is_ascii_digit());
            if numeric {
                result.push(Replacement {
                    start: index,
                    end: index + 1,
                    text: format!("{core}%"),
                });
            }
        }
        result
    }

    /// "восемь девятьсот шестнадцать, сто двадцать три, сорок пять, шестьдесят
    /// семь" and "плюс семь девятьсот три …": eleven digits, whatever pauses
    /// parted them. "Ноль один" is "01" here, "ноль-ноль" is "00".
    fn phone(&self, found: &[Group], index: usize) -> Option<(usize, Replacement)> {
        let first = &found[index];
        let is_start = first.words == 1
            && !first.ordinal
            && (first.value == 8
                || (first.value == 7
                    && self.is_open(first.start - 1)
                    && self.word(first.start - 1).as_deref() == Some("плюс")));
        if !is_start {
            return None;
        }
        let mut parts = vec![first.value.to_string()];
        let mut last = index;
        let mut end = first.end;
        let mut after_zero = false;
        while parts.concat().len() < 11 {
            let is_near = self
                .piece(end)
                .is_some_and(|piece| matches!(piece.tail(), "" | ","));
            if !is_near {
                break;
            }
            if self.word(end + 1).as_deref() == Some("ноль-ноль") {
                parts.push("00".to_string());
                end += 1;
                after_zero = false;
                continue;
            }
            let Some(group) = found.get(last + 1).filter(|group| {
                group.start == end + 1 && !group.ordinal && group.scales == 0 && group.value < 1_000
            }) else {
                break;
            };
            let is_digit = group.words == 1 && group.value < 10;
            match parts.last_mut().filter(|_| after_zero && is_digit) {
                Some(zero) => {
                    zero.push_str(&group.value.to_string());
                    after_zero = false;
                }
                None => {
                    parts.push(group.value.to_string());
                    after_zero = is_digit && group.value == 0;
                }
            }
            last += 1;
            end = group.end;
        }
        // "Семьсот тридцать три ноль восемь" is "700 33 08".
        if parts.concat().len() == 9 && parts.len() > 2 && parts[2].len() == 3 {
            let rest = parts[2].split_off(1);
            if rest.starts_with('0') {
                return None;
            }
            parts[2].push_str("00");
            parts.insert(3, rest);
        }
        let is_phone = parts.concat().len() == 11
            && parts[1].len() == 3
            && parts[1].starts_with(['3', '4', '8', '9']);
        let replacement = Replacement {
            start: first.start,
            end,
            text: parts.join(" "),
        };
        is_phone.then_some((last, replacement))
    }

    /// "семнадцатого ноль четвёртого двадцать шестого" is "17.04.26".
    fn short_date(&self, found: &[Group], index: usize) -> Option<(usize, Replacement)> {
        let follows = |at: usize| {
            found.get(at).filter(|group| {
                group.start == found[at - 1].end + 1 && self.is_open(found[at - 1].end)
            })
        };
        let day = &found[index];
        let zero = follows(index + 1)?;
        let month = follows(index + 2)?;
        let is_date = day.ordinal
            && (1..=31).contains(&day.value)
            && zero.value == 0
            && zero.words == 1
            && month.ordinal
            && (1..=9).contains(&month.value);
        if !is_date {
            return None;
        }
        let mut text = format!("{:02}.0{}", day.value, month.value);
        let mut last = index + 2;
        if let Some(year) = follows(index + 3).filter(|year| {
            year.ordinal
                && ((10..=99).contains(&year.value) || (1_900..2_100).contains(&year.value))
        }) {
            text = format!("{text}.{}", year.value);
            last += 1;
        }
        Some((
            last,
            Replacement {
                start: day.start,
                end: found[last].end,
                text,
            },
        ))
    }

    fn literal(&self, group: &Group, text: String) -> Replacement {
        Replacement {
            start: group.start,
            end: group.end,
            text,
        }
    }

    /// A connector, and perhaps a sign, between two numbers: "пяти до 15",
    /// "минус пяти до плюс 10".
    fn joins(&self, end: isize, start: isize) -> bool {
        if !self.is_open(end)
            || !self.is_open(end + 1)
            || !is_in(CONNECTORS, self.word(end + 1).as_deref())
        {
            return false;
        }
        start == end + 2
            || (start == end + 3
                && self.is_open(end + 2)
                && self.word(end + 2).is_some_and(|word| sign(&word).is_some()))
    }

    /// "двадцатые", "в девяностых": a decade, never a day or a year.
    fn is_decade(&self, group: &Group) -> bool {
        self.word(group.end)
            .is_some_and(|last| DECADE_ENDINGS.iter().any(|ending| last.ends_with(ending)))
    }

    /// "сорок втором" is "42-м", "девяностых" is "90-х", and before "век" or
    /// "тысячелетие" a Roman numeral: "XXI".
    fn ordinal_text(&self, group: &Group, century: bool) -> Option<String> {
        // "Людовик Четырнадцатый": a capital inside a sentence is a name.
        let capital = self
            .core(group.start)
            .chars()
            .next()
            .is_some_and(char::is_uppercase);
        let mid_sentence = self
            .piece(group.start - 1)
            .is_some_and(|piece| !piece.tail().contains(['.', '!', '?', '…']));
        if group.start > 0 && capital && mid_sentence {
            return None;
        }
        if century {
            return Some(roman(group.value));
        }
        // "Людовик четырнадцатый", "при Людовике четырнадцатом": after a name
        // inside a sentence.
        let after_name = group.start > 1
            && self
                .core(group.start - 1)
                .chars()
                .next()
                .is_some_and(char::is_uppercase)
            && self.is_open(group.start - 1)
            && self
                .piece(group.start - 2)
                .is_some_and(|piece| !piece.tail().contains(['.', '!', '?', '…']));
        if after_name {
            return None;
        }
        if group.value < 11 {
            return None;
        }
        let last = self.word(group.end)?;
        let suffix = ordinal_suffix(&last)?;
        // "в сотый раз", "тысячный": a round ordinal said as one word. Of those
        // only the decade "двухтысячные" is written.
        if group.words == 1 && group.value >= 100 && !self.is_decade(group) {
            return None;
        }
        Some(format!("{}-{suffix}", digits(group.value)))
    }

    fn plain(&self, group: &Group) -> Replacement {
        self.literal(group, digits(group.value))
    }

    /// A time, a range or a code: numbers said one after another.
    fn read_run(&self, run: &[Group]) -> Option<Replacement> {
        if !run.iter().all(|group| !group.ordinal && group.scales == 0) {
            return None;
        }
        let (first, last) = (&run[0], &run[run.len() - 1]);
        let span = |text: String| Replacement {
            start: first.start,
            end: last.end,
            text,
        };
        let before = self.word(first.start - 1);
        let before_open = first.start > 0 && self.is_open(first.start - 1);
        let after = if self.is_open(last.end) {
            self.word(last.end + 1)
        } else {
            None
        };
        let counted = is_in(COUNTED_WORDS, after.as_deref());
        // "с 10 ноль ноль": the recognizer wrote the hour.
        if run.len() == 2
            && before_open
            && first.value == 0
            && run.iter().all(|group| group.words == 1 && group.value < 10)
            && self.is_open(first.start - 2)
            && is_in(TIME_PREPOSITIONS, self.word(first.start - 2).as_deref())
        {
            let hour = before.clone().unwrap_or_default();
            if hour.len() <= 2 && hour.parse::<u8>().is_ok_and(|hour| hour < 24) {
                return Some(Replacement {
                    start: first.start - 1,
                    end: last.end,
                    text: format!("{hour}:0{}", last.value),
                });
            }
        }
        // "в четырнадцать тридцать", "на шестнадцать ноль ноль".
        if before_open
            && is_in(TIME_PREPOSITIONS, before.as_deref())
            && !counted
            && (0..=23).contains(&first.value)
        {
            if run.len() == 2 && (10..=59).contains(&run[1].value) {
                return Some(span(format!("{}:{}", first.value, run[1].value)));
            }
            if run.len() == 3
                && run[1].value == 0
                && run[1].words == 1
                && (0..=9).contains(&run[2].value)
                && run[2].words == 1
            {
                return Some(span(format!("{}:0{}", first.value, run[2].value)));
            }
        }
        // "питон три двенадцать" is 3.12, "порт восемьдесят восемьдесят" 8080.
        if run.len() == 2 && before_open && !counted {
            if first.value < 10 && is_in(VERSIONED_NAMES, before.as_deref()) {
                return Some(span(format!("{}.{}", first.value, run[1].value)));
            }
            if is_in(PORT_WORDS, before.as_deref())
                && (10..=99).contains(&first.value)
                && (10..=99).contains(&run[1].value)
            {
                return Some(span(format!("{}{}", first.value, run[1].value)));
            }
        }
        // "десять пятнадцать минут".
        if run.len() == 2
            && run[1].value > first.value
            && run[1].value >= 10
            && first.value >= 1
            && run[1].value <= 2 * first.value + 10
        {
            return Some(span(format!(
                "{}–{}",
                digits(first.value),
                digits(run[1].value)
            )));
        }
        // "индекс сто двадцать три четыреста пятьдесят шесть": two numbers
        // from ten up that are not a range are a code, written as said.
        if run.len() == 2 && first.value >= 10 && run[1].value >= 10 {
            return Some(span(format!("{} {}", first.value, run[1].value)));
        }
        // A phone number or a code.
        if run.len() >= 3 {
            let values: Vec<String> = run.iter().map(|group| group.value.to_string()).collect();
            if run
                .iter()
                .all(|group| group.words == 1 && (0..=9).contains(&group.value))
            {
                return Some(span(values.join("")));
            }
            return Some(span(values.join(" ")));
        }
        None
    }

    /// One number on its own.
    fn read_one(&self, group: &Group, index: usize, found: &[Group]) -> Option<Replacement> {
        let before = self.word(group.start - 1);
        let before_open = group.start > 0 && self.is_open(group.start - 1);
        // "Опять двадцать пять" is a saying.
        if before_open && group.value == 25 && before.as_deref() == Some("опять") {
            return None;
        }
        // "с 10 тридцати до одиннадцати": the recognizer wrote half of a time.
        let is_hour = before
            .as_deref()
            .is_some_and(|hour| hour.len() <= 2 && hour.parse::<u8>().is_ok_and(|hour| hour < 24));
        if before_open
            && is_hour
            && !group.ordinal
            && (10..=59).contains(&group.value)
            && self.is_open(group.start - 2)
            && is_in(TIME_PREPOSITIONS, self.word(group.start - 2).as_deref())
            && (!self.is_open(group.end)
                || is_in(
                    &["до", "и", "утра", "вечера", "дня"],
                    self.word(group.end + 1).as_deref(),
                ))
        {
            return Some(Replacement {
                start: group.start - 1,
                end: group.end,
                text: format!("{}:{}", before.unwrap_or_default(), group.value),
            });
        }
        if group.bare_scale_start && group.words == 1 {
            return None;
        }
        let first = self.word(group.start).unwrap_or_default();
        let next = if self.is_open(group.end) {
            self.word(group.end + 1)
        } else {
            None
        };
        let next = next.as_deref();
        let next_is_unit = next.is_some_and(is_unit);
        let next_is_percent = is_in(PERCENT_WORDS, next);
        let following = found
            .get(index + 1)
            .filter(|following| following.start == group.end + 2);

        // "три целых четырнадцать сотых", "семь и четыре десятых".
        if let Some(following) = following {
            if (is_in(WHOLE_WORDS, next) || next == Some("и"))
                && self.is_open(group.end + 1)
                && !following.ordinal
                && following.scales == 0
                && self.is_open(following.end)
                && group.scales == 0
            {
                if let Some(places) = self
                    .word(following.end + 1)
                    .as_deref()
                    .and_then(fraction_digits)
                {
                    let decimals = following.value.to_string();
                    if decimals.len() <= places {
                        let padded = format!("{}{decimals}", "0".repeat(places - decimals.len()));
                        return self.with_suffix(
                            group.start,
                            following.end + 1,
                            format!("{},{padded}", group.value),
                            false,
                        );
                    }
                }
            }
        }
        // "три запятая пять": a decimal said with its comma.
        if let Some(following) = following {
            if next == Some("запятая")
                && self.is_open(group.end + 1)
                && group.scales == 0
                && !following.ordinal
                && following.scales == 0
                && following.value > 0
            {
                return self.with_suffix(
                    group.start,
                    following.end,
                    format!("{},{}", group.value, following.value),
                    false,
                );
            }
        }
        // A fraction this stage does not read ("три четвёртых") keeps the
        // whole number in words rather than half of it in digits.
        if is_in(WHOLE_WORDS, next) {
            return None;
        }
        // "тридцать шесть и шесть", "девяносто два и пять": a temperature or a
        // rate, said the short way. Only a number from ten up, then one digit
        // that ends the sentence or comes before a percent word, both in the
        // nominative.
        if let Some(tenth) = following {
            let nominative = (group.start..=tenth.end)
                .all(|at| at == group.end + 1 || is_in(NOMINATIVES, self.word(at).as_deref()));
            let starts_clean = group.start == 0
                || (self.is_open(group.start - 1)
                    && self
                        .word(group.start - 1)
                        .is_none_or(|before| before != "и" && !is_number_word(&before)));
            if next == Some("и")
                && self.is_open(group.end + 1)
                && (10..=999).contains(&group.value)
                && group.scales == 0
                && tenth.words == 1
                && !tenth.ordinal
                && (1..=9).contains(&tenth.value)
                && nominative
                && starts_clean
            {
                let after = if self.is_open(tenth.end) {
                    self.word(tenth.end + 1)
                } else {
                    None
                };
                // The end of the sentence, so "страницы двенадцать и три, а
                // также пятнадцать" stays a list.
                let ends_sentence = tenth.end == self.count() - 1
                    || self
                        .piece(tenth.end)
                        .and_then(|piece| piece.tail().chars().next())
                        .is_some_and(|c| ".!?…".contains(c));
                if ends_sentence || is_in(PERCENT_WORDS, after.as_deref()) {
                    return self.with_suffix(
                        group.start,
                        tenth.end,
                        format!("{},{}", group.value, tenth.value),
                        false,
                    );
                }
            }
        }
        // "два с половиной миллиона", "шестнадцать с половиной процентов".
        if next == Some("с")
            && self.is_open(group.end + 1)
            && self.word(group.end + 2).as_deref() == Some("половиной")
            && group.scales == 0
        {
            return self.with_suffix(
                group.start,
                group.end + 2,
                format!("{},5", group.value),
                group.value < 10,
            );
        }
        // "версия два точка ноль".
        if let Some(following) = following {
            if next == Some("точка")
                && self.is_open(group.end + 1)
                && !following.ordinal
                && following.scales == 0
                && group.scales == 0
                && (1..=2)
                    .any(|back| is_in(VERSION_WORDS, self.word(group.start - back).as_deref()))
            {
                return Some(Replacement {
                    start: group.start,
                    end: following.end,
                    text: format!("{}.{}", group.value, following.value),
                });
            }
        }

        if next_is_percent {
            return Some(Replacement {
                start: group.start,
                end: group.end + 1,
                text: format!("{}%", digits(group.value)),
            });
        }
        // "в девять утра", "к семи вечера": an hour, written as one.
        if is_in(PARTS_OF_DAY, next)
            && (1..=12).contains(&group.value)
            && group.scales == 0
            && self.is_open(group.start - 1)
            && is_in(TIME_PREPOSITIONS, self.word(group.start - 1).as_deref())
        {
            return Some(self.plain(group));
        }
        // "подъезд три, квартира пять", "глава два и".
        let is_numbered = before_open
            && is_in(NUMBERED, before.as_deref())
            && group.words == 1
            && !matches!(group.value, 0 | 1)
            && (!self.is_open(group.end) || matches!(next, None | Some("и" | "в" | "на" | "до")));
        if is_numbered {
            return Some(self.plain(group));
        }
        if group.value < 10 && !next_is_unit {
            return None;
        }
        if group.words == 1 && !next_is_unit {
            if first == "сорока"
                && !is_in(AMOUNT_PREPOSITIONS, self.word(group.start - 1).as_deref())
            {
                return None;
            }
            if first == "сто"
                && (next == Some("раз")
                    || next == Some("лет")
                    || self.word(group.start - 1).as_deref() == Some("все"))
            {
                return None;
            }
        }
        if group.round_scale {
            let scale = self
                .word(group.end)
                .and_then(|word| cardinals().get(word.as_str()).copied())?;
            return Some(Replacement {
                start: group.start,
                end: group.end,
                text: format!(
                    "{} {}",
                    digits(group.value / scale.value),
                    self.core(group.end)
                ),
            });
        }
        Some(self.plain(group))
    }

    /// A decimal, with a percent sign or a scale word after it when one was
    /// said: "1,5%", "2,5 миллиона".
    fn with_suffix(
        &self,
        start: isize,
        end: isize,
        number: String,
        require_unit: bool,
    ) -> Option<Replacement> {
        let next = if self.is_open(end) {
            self.word(end + 1)
        } else {
            None
        };
        if is_in(PERCENT_WORDS, next.as_deref()) {
            return Some(Replacement {
                start,
                end: end + 1,
                text: format!("{number}%"),
            });
        }
        if next
            .as_deref()
            .and_then(|next| cardinals().get(next))
            .is_some_and(|scale| scale.kind == Kind::Scale)
        {
            return Some(Replacement {
                start,
                end: end + 1,
                text: format!("{number} {}", self.core(end + 1)),
            });
        }
        if require_unit && !next.as_deref().is_some_and(is_unit) {
            return None;
        }
        Some(Replacement {
            start,
            end,
            text: number,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::write;

    /// The same cases as `RussianNumbersTests.swift`.
    fn assert_writes(cases: &[(&str, &str)]) {
        for (input, expected) in cases {
            assert_eq!(write(input), *expected, "{input}");
            assert_eq!(write(expected), *expected, "idempotent: {input}");
        }
    }

    #[test]
    fn writes_cardinals_in_digits() {
        assert_writes(&[
            (
                "В отчёте две тысячи пятьсот сорок три строки.",
                "В отчёте 2543 строки.",
            ),
            (
                "На складе осталось сто двадцать восемь коробок.",
                "На складе осталось 128 коробок.",
            ),
            (
                "Население города один миллион двести тысяч человек.",
                "Население города 1 200 000 человек.",
            ),
            (
                "Нам нужно сорок пять стульев и двенадцать столов.",
                "Нам нужно 45 стульев и 12 столов.",
            ),
            ("Это заняло двадцать одну минуту.", "Это заняло 21 минуту."),
            ("Работаем с десяти до восемнадцати.", "Работаем с 10 до 18."),
            (
                "Между десятью и одиннадцатью вечера.",
                "Между 10 и 11 вечера.",
            ),
            ("Ему около сорока лет.", "Ему около 40 лет."),
            ("Сорок пять из ста семнадцати лыжниц.", "45 из 117 лыжниц."),
            ("Одна тысяча девятьсот.", "1900."),
            (
                "Бюджет проекта три миллиона рублей.",
                "Бюджет проекта 3 миллиона рублей.",
            ),
            (
                "Переведи мне пятнадцать тысяч рублей до пятницы.",
                "Переведи мне 15 тысяч рублей до пятницы.",
            ),
            (
                "Население чуть менее сорока тысяч жителей.",
                "Население чуть менее 40 тысяч жителей.",
            ),
        ]);
    }

    #[test]
    fn writes_small_numbers_only_with_a_unit() {
        assert_writes(&[
            (
                "Купи пять килограммов картошки.",
                "Купи 5 килограммов картошки.",
            ),
            ("Скидка пять процентов.", "Скидка 5%."),
            ("Скидка двадцать процентов.", "Скидка 20%."),
            ("Сто процентов предоплата.", "100% предоплата."),
            (
                "Это стоило 20 процентов бюджета.",
                "Это стоило 20% бюджета.",
            ),
            (
                "Цена девятьсот девяносто девять рублей девяносто копеек.",
                "Цена 999 рублей 90 копеек.",
            ),
            ("от пяти до пятнадцати человек", "от 5 до 15 человек"),
            ("Двадцать четыре на семь.", "24 на 7."),
            ("Квартира сорок два, этаж семь.", "Квартира 42, этаж семь."),
        ]);
    }

    #[test]
    fn writes_decimals() {
        assert_writes(&[
            (
                "Число пи равно три целых четырнадцать сотых.",
                "Число пи равно 3,14.",
            ),
            ("Ноль целых пять десятых литра.", "0,5 литра."),
            (
                "Инфляция составила восемь и три десятых процента.",
                "Инфляция составила 8,3%.",
            ),
            (
                "Мы привлекли два с половиной миллиона долларов.",
                "Мы привлекли 2,5 миллиона долларов.",
            ),
            ("Ставка шестнадцать с половиной процентов.", "Ставка 16,5%."),
            ("Вес два с половиной килограмма.", "Вес 2,5 килограмма."),
            (
                "Конверсия выросла на полтора процента.",
                "Конверсия выросла на 1,5%.",
            ),
            ("Полторы тысячи рублей.", "1,5 тысячи рублей."),
            ("Температура тридцать шесть и шесть.", "Температура 36,6."),
            ("Курс доллара девяносто два и пять.", "Курс доллара 92,5."),
            ("Ставка двенадцать и пять процентов.", "Ставка 12,5%."),
            ("Рост три запятая пять процента.", "Рост 3,5%."),
            (
                "Обнови до версии три точка одиннадцать.",
                "Обнови до версии 3.11.",
            ),
            ("Версия два точка ноль.", "Версия 2.0."),
        ]);
    }

    #[test]
    fn writes_times_dates_and_years() {
        assert_writes(&[
            ("Встреча в четырнадцать тридцать.", "Встреча в 14:30."),
            ("Перенесём на шестнадцать ноль ноль.", "Перенесём на 16:00."),
            ("Будильник на шесть сорок пять.", "Будильник на 6:45."),
            ("Дедлайн двадцать пятого декабря.", "Дедлайн 25 декабря."),
            ("Первого января офис закрыт.", "1 января офис закрыт."),
            ("Отчёт нужен к третьему марта.", "Отчёт нужен к 3 марта."),
            (
                "Родился в тысяча девятьсот девяносто первом году.",
                "Родился в 1991 году.",
            ),
            (
                "Это было в две тысячи двадцать шестом году.",
                "Это было в 2026 году.",
            ),
            (
                "Отпуск с пятнадцатого по тридцатое июля.",
                "Отпуск с 15 по 30 июля.",
            ),
            (
                "Через две недели, двенадцатого числа.",
                "Через две недели, 12 числа.",
            ),
            ("Созвон завтра в девять утра.", "Созвон завтра в 9 утра."),
            ("Приходи к семи вечера.", "Приходи к 7 вечера."),
            (
                "Урок с 10 ноль ноль до одиннадцати тридцати.",
                "Урок с 10:00 до 11:30.",
            ),
            (
                "Я занят с 10 тридцати до одиннадцати пятнадцати.",
                "Я занят с 10:30 до 11:15.",
            ),
        ]);
    }

    #[test]
    fn writes_ranges_and_codes() {
        assert_writes(&[
            ("Подожди десять пятнадцать минут.", "Подожди 10–15 минут."),
            ("Поставь питон три двенадцать.", "Поставь питон 3.12."),
            ("Сервер на порту восемьдесят восемьдесят.", "Сервер на порту 8080."),
            (
                "Мой номер восемь девятьсот шестнадцать сто двадцать три сорок пять шестьдесят семь.",
                "Мой номер 8 916 123 45 67.",
            ),
            ("Код подтверждения четыре семь два девять.", "Код подтверждения 4729."),
            ("Индекс сто двадцать три четыреста пятьдесят шесть.", "Индекс 123 456."),
            ("Номер заказа пятьсот пять пятьсот пять.", "Номер заказа 505 505."),
            ("Пин код ноль ноль семь три.", "Пин код 0073."),
        ]);
    }

    #[test]
    fn keeps_what_is_not_written_in_digits() {
        for text in [
            "Созвон завтра в девять.",
            "Опять двадцать пять, всё сломалось.",
            "У нас шесть, семь, восемь и девять.",
            "Прочитал главу два раза.",
            "Уехал на два дня.",
            "Провёл там три ночи.",
            "Погибли два полицейских.",
            "Приду через два три дня.",
            "Тысячи людей вышли на улицы.",
            "Тысяча извинений.",
            "Сто раз тебе говорил.",
            "Я на все сто уверен.",
            "Сто лет назад.",
            "Белобокая сорока прилетела.",
            "Полтора часа ждали.",
            "Людовик Четырнадцатый правил долго.",
            "При Людовике четырнадцатом было иначе.",
            "Плюс минус пять минут.",
            "Говорю тебе в сотый раз.",
            "Он стал сотым покупателем.",
            "Это уже десятый звонок.",
            "Пятые классы ушли домой.",
            "Двадцать девять целых три четвёртых.",
            "Напиши `сто двадцать` в коде.",
            "Двісті тисяч гривень.",
        ] {
            assert_eq!(write(text), text);
        }
        assert_eq!(
            write("Нужны страницы двенадцать и три, а также пятнадцать."),
            "Нужны страницы 12 и 3, а также 15."
        );
    }

    /// Ordinals from eleven on, with the ending that was said, centuries in
    /// Roman numerals, decades, and a sign before a number.
    #[test]
    fn writes_ordinals_and_signs() {
        assert_writes(&[
            ("Мы живём в двадцать первом веке.", "Мы живём в XXI веке."),
            (
                "Это было в пятом веке до нашей эры.",
                "Это было в V веке до нашей эры.",
            ),
            (
                "Одиннадцатый, двенадцатый и тринадцатый века.",
                "XI, XII и XIII века.",
            ),
            ("С пятнадцатого по семнадцатый век.", "С XV по XVII век."),
            ("Офис на сорок втором этаже.", "Офис на 42-м этаже."),
            ("Обнови до девятнадцатой версии.", "Обнови до 19-й версии."),
            ("Встретимся двадцать пятого.", "Встретимся 25-го."),
            ("Это было в девяностых годах.", "Это было в 90-х годах."),
            ("Двухтысячные прошли быстро.", "2000-е прошли быстро."),
            ("Одиннадцатый класс.", "11-й класс."),
            ("Третьего числа.", "3 числа."),
            ("На улице минус десять градусов.", "На улице -10 градусов."),
            ("Завтра плюс 5 и солнце.", "Завтра +5 и солнце."),
            (
                "Мой номер плюс семь девятьсот двенадцать триста сорок пять шестьдесят семь восемьдесят девять.",
                "Мой номер +7 912 345 67 89.",
            ),
            ("Офис плюс 7-812-321-4560.", "Офис +7-812-321-4560."),
            (
                "Мой номер восемь девятьсот шестнадцать, сто двадцать три, сорок пять, шестьдесят семь.",
                "Мой номер 8 916 123 45 67.",
            ),
            (
                "Телефон плюс семь, девятьсот три пятьсот пятьдесят пять ноль один двадцать.",
                "Телефон +7 903 555 01 20.",
            ),
            (
                "Линия восемь восемьсот пятьсот пятьдесят ноль-ноль сорок.",
                "Линия 8 800 550 00 40.",
            ),
            (
                "Номер восемь девятьсот двадцать один семьсот тридцать три ноль восемь.",
                "Номер 8 921 700 33 08.",
            ),
            (
                "Договор от семнадцатого ноль четвёртого двадцать шестого.",
                "Договор от 17.04.26.",
            ),
            (
                "Дом сорок восемь, подъезд три, квартира пять.",
                "Дом 48, подъезд 3, квартира 5.",
            ),
            ("Скидка минус двадцать процентов.", "Скидка -20%."),
            (
                "Пятнадцать минус тринадцать будет два.",
                "15 минус 13 будет два.",
            ),
            ("Сто тысяч плюс двадцать процентов.", "100 тысяч плюс 20%."),
            (
                "От минус пяти до плюс десяти градусов.",
                "От -5 до +10 градусов.",
            ),
            ("Плюс минус пять градусов.", "Плюс минус 5 градусов."),
            ("Двадцатые числа месяца.", "20-е числа месяца."),
            ("В Европе двенадцатого века.", "В Европе XII века."),
        ]);
    }
}
