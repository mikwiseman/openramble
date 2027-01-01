//! Missing marks in short Russian dictations. Port of RussianMarks.swift.
//! Read the words before adding anything. A new capital is never evidence
//! for a comma, and a new comma never turns a statement into a question.

use crate::cyrillic::{is_not_russian, is_russian_letter};
use crate::dictionary::DictionaryReplacement;
use crate::false_stops::SHORTENED;
use crate::written::Pieces;
use crate::yo;

pub(crate) fn apply(text: String, source: &str, replacements: &[DictionaryReplacement]) -> String {
    if !source.starts_with(is_russian_letter)
        || !(2..=8).contains(&source.split_whitespace().take(9).count())
        || !source
            .chars()
            .all(|c| is_russian_letter(c) || " ,.!?-".contains(c))
        || is_not_russian(source)
    {
        return text;
    }
    let mut pieces = Pieces::new(&text);
    let items = &mut pieces.items;
    if !(2..=8).contains(&items.len())
        || items.iter().any(|p| {
            p.locked
                || p.core()
                    .split('-')
                    .any(|s| s.is_empty() || !s.chars().all(is_russian_letter))
        })
    {
        return text;
    }

    let lower: Vec<_> = items.iter().map(|p| p.word()).collect();
    let words: Vec<_> = lower.iter().map(String::as_str).collect();
    if !replacements.is_empty() {
        let taught = yo::taught_words(replacements.iter().map(|r| r.written.as_str()));
        if words.iter().any(|&w| taught.contains(&yo::fold(w))) {
            return text;
        }
    }

    // Never infer a clause across a surviving sentence break.
    let last = items.len() - 1;
    if items[..last].iter().any(|p| !matches!(p.tail(), "" | ",")) {
        return text;
    }

    let address = vocative(&words);
    let start = address.map_or(0, |i| i + 1);
    let question = start < last
        && items[start..last].iter().all(|p| p.tail().is_empty())
        && is_question(&words[start..]);
    for i in 0..=last {
        let add_comma = i < last
            && items[i].tail().is_empty()
            && (address == Some(i + 1)
                || (!items[i + 1].text.starts_with(char::is_uppercase)
                    && comma(&words, i, address)));
        let piece = &mut items[i];
        let w = words[i];
        if NAMES.contains(&w)
            || OTHER_CASES.contains(&w)
            || (address == Some(i)
                && matches!(w, "катя" | "маша" | "коля" | "женя" | "юля" | "паша"))
        {
            if let Some(first) = piece.text.chars().next().filter(|c| c.is_lowercase()) {
                piece
                    .text
                    .replace_range(..first.len_utf8(), &first.to_uppercase().to_string());
            }
        }
        if add_comma {
            piece.text.push(',');
        }
    }
    if question && matches!(items[last].tail(), "" | ".") && !SHORTENED.contains(&words[last]) {
        let end = items[last].core().len();
        items[last].text.replace_range(end.., "?");
    }
    pieces.rendered()
}

// The addressee must follow a greeting or open the take before a request.
// In particular “Оля уже пришла” and “позвони Оле” have no address.
fn vocative(w: &[&str]) -> Option<usize> {
    let i = match w {
        ["привет" | "здравствуйте" | "здравствуй" | "спасибо", ..] => {
            1
        }
        ["добрый", "день" | "вечер", ..] | ["доброе", "утро", ..] => 2,
        _ => 0,
    };
    let name = w.get(i)?;
    if !NAMES.contains(name) && !ADDRESS_WORDS.contains(name) {
        return None;
    }
    let rest = &w[i + 1..];
    let direct = rest.first().is_some_and(|next| TO_LISTENER.contains(next))
        || matches!(
            rest,
            ["как", "дела" | "ты" | "вы", ..]
                | ["доброе", "утро", ..]
                | ["добрый", "день" | "вечер", ..]
                | ["мне", "нужно" | "надо", ..]
        );
    (direct
        || (i > 0 && (rest.is_empty() || matches!(rest, ["очень" | "все" | "всё" | "уже", ..]))))
    .then_some(i)
}

fn comma(w: &[&str], i: usize, address: Option<usize>) -> bool {
    let left = w[i];
    let right = w[i + 1];
    if address == Some(i) {
        return true;
    }
    if left == "пожалуйста" || right == "пожалуйста" {
        // The particle can be the word being discussed, or part of a reply.
        let at = if left == "пожалуйста" {
            i
        } else {
            i + 1
        };
        return at == 0
            || (w[at - 1].chars().count() > 1
                && !matches!(w[at - 1], "слово" | "слова" | "вот" | "ну" | "всегда" | "и"));
    }
    if right == "спасибо" && i == 0 && RESPONSES.contains(&left) {
        return true;
    }
    if left == "спасибо" && (i == 0 || (i == 1 && RESPONSES.contains(&w[0]))) {
        return AFTER_THANKS.contains(&right)
            || (right == "до" && w.get(i + 2) == Some(&"свидания"));
    }
    // “Знаешь что, давай завтра” opens a proposal: nobody is asked what they know.
    if matches!(left, "знаешь" | "знаете")
        && right == "что"
        && (i == 0 || !matches!(w[i - 1], "ты" | "вы" | "не"))
    {
        return false;
    }
    // A question word on its own is not enough. “Ты когда приедешь?”
    // has no subordinate clause, and “скажи что угодно” is an idiom.
    PREDICATES.contains(&left)
        && matches!(
            right,
            "если" | "что" | "когда" | "сколько" | "почему" | "кто" | "где" | "куда"
        )
        && w.get(i + 2)
            .is_some_and(|&next| !matches!(next, "ли" | "угодно" | "попало" | "ни"))
}

// Direct questions only. “Не знаю, когда ...” and “когда придёшь,
// позвони” can both contain a question word without asking anything.
fn is_question(words: &[&str]) -> bool {
    let w = words.strip_prefix(&["а"]).unwrap_or(words);
    if w.iter().any(|s| {
        matches!(
            *s,
            "то" | "тогда" | "тот" | "того" | "тому" | "тем" | "ни" | "если" | "но"
        )
    }) || answers(w)
    {
        return false;
    }
    match w {
        [first, "ли", ..] => QUESTION_LI.contains(first),
        ["во", "сколько", ..]
        | ["как", "дела" | "здоровье" | "самочувствие"]
        | ["как", "работает" | "добраться" | "записаться", ..] => {
            true
        }
        ["сколько", "стоит" | "стоят" | "дней" | "ехать" | "ждать" | "нужно" | "осталось" | "выйдет", ..] => {
            true
        }
        ["что", "делать"]
        | ["что", "значит" | "лучше" | "случилось" | "нового" | "посоветуете", ..] => {
            true
        }
        ["когда", "будет" | "будут" | "лучше" | "можно" | "откроется" | "приедет" | "придет" | "придёт", rest @ ..] => {
            !rest.iter().any(|s| {
                TO_LISTENER.contains(s)
                    || PREDICATES.contains(s)
                    || s.ends_with("ите")
                    || s.ends_with("йте")
            })
        }
        ["почему" | "зачем" | "откуда" | "где" | "куда" | "кто", next, ..] => {
            !w.contains(&"там")
                && !matches!(*next, "бы" | "уж" | "ж" | "как" | "кого" | "куда" | "где")
        }
        _ => false,
    }
}

// “Куда он делся, не знаю” and “кто придёт, напишите мне” begin like a
// question and tell or ask for something else.
fn answers(w: &[&str]) -> bool {
    w.iter().skip(1).any(|s| TELLERS.contains(s))
        || w.windows(2)
            .any(|pair| pair[0] == "не" && UNKNOWNS.contains(&pair[1]))
}

// Only exact forms. Avoid ordinary words such as “вера”, “света”,
// “семена” and “кости”, even next to a capitalized name.
#[rustfmt::skip]
const NAMES: &[&str] = &[
    "александр", "алексей", "андрей", "анна", "антон", "аня", "артём", "борис", "валентин",
    "виктор", "владимир", "глеб", "дарья", "даша", "денис", "дима", "дмитрий", "егор", "екатерина",
    "елена", "иван", "игорь", "илья", "ирина", "кирилл", "ксения", "лена", "максим", "мария",
    "михаил", "миша", "наталья", "наташа", "никита", "николай", "олег", "ольга", "оля", "павел",
    "петр", "пётр", "петя", "саша", "сергей", "татьяна", "юлия",
];

#[rustfmt::skip]
const OTHER_CASES: &[&str] = &[
    "александра", "александру", "александром", "алексея", "алексею", "алексеем", "андрея", "андрею",
    "андреем", "анны", "анне", "анну", "анной", "антона", "антону", "антоном", "ани", "ане", "аню",
    "аней", "артёма", "артёму", "артёмом", "димы", "диме", "диму", "димой", "дмитрия", "дмитрию",
    "дмитрием", "екатерины", "екатерине", "екатерину", "екатериной", "елены", "елене", "елену",
    "еленой", "ивана", "ивану", "иваном", "игоря", "игорю", "игорем", "ирины", "ирине", "ирину",
    "ириной", "кирилла", "кириллу", "кириллом", "максиму", "максимом", "марии", "марию", "марией",
    "михаила", "михаилу", "михаилом", "натальи", "наталье", "наталью", "натальей", "ольги", "ольге",
    "ольгу", "ольгой", "павла", "павлу", "павлом", "пети", "пете", "петю", "петей", "саши", "сашу",
    "сашей", "сергея", "сергею", "сергеем",
];

#[rustfmt::skip]
const ADDRESS_WORDS: &[&str] = &[
    "доктор", "коллеги", "ребята", "друзья", "девушка", "мама", "папа", "мам", "пап", "ребят",
    "коллега", "катя", "маша", "коля", "женя", "юля", "паша",
];

#[rustfmt::skip]
const TO_LISTENER: &[&str] = &[
    "я", "мы", "ты", "вы", "привет", "здравствуйте", "здравствуй", "спасибо", "пожалуйста",
    "извини", "извините", "можно", "можешь", "можете", "сможешь", "сможете", "будешь", "будете",
    "давай", "давайте", "проверь", "проверьте", "пришлите", "посмотри", "посмотрите", "скинь",
    "скиньте", "подскажи", "подскажите", "скажи", "скажите", "напиши", "напишите", "позвони",
    "позвоните", "отправь", "отправьте", "помоги", "помогите", "передай", "передайте", "объясни",
    "объясните", "сделай", "сделайте", "уточни", "уточните", "напомни", "напомните", "перезвони",
    "перезвоните",
];

#[rustfmt::skip]
const RESPONSES: &[&str] = &[
    "да", "нет", "хорошо", "ладно", "понял", "поняла", "понятно", "отлично", "ок", "окей", "ясно",
    "готово",
];

#[rustfmt::skip]
const AFTER_THANKS: &[&str] = &[
    "что", "я", "мы", "все", "всё", "это", "этот", "теперь", "уже", "дальше", "больше", "буду",
    "будем", "понял", "поняла", "получилось", "получил", "получила", "помогло", "помогли",
    "принято", "договорились", "хватит",
];

#[rustfmt::skip]
const PREDICATES: &[&str] = &[
    "сказать", "скажи", "скажите", "сказал", "сказала", "сказали", "говорю", "говорят", "думаю",
    "думаем", "думал", "думала", "считаю", "знаю", "знаем", "знаешь", "знаете", "понял", "поняла",
    "понимаю", "вижу", "видишь", "видим", "помню", "помнишь", "слышал", "слышала", "слышу", "хочу",
    "хотим", "надеюсь", "надеемся", "уверен", "уверена", "кажется", "значит", "боюсь", "напиши",
    "напишите", "написал", "написала", "объясни", "объясните", "уточни", "уточните", "подскажи",
    "подскажите", "проверь", "проверьте", "позвони", "позвоните", "сообщи", "сообщите", "напомни",
    "напомните", "покажи", "покажите", "посмотри", "посмотрите", "спроси", "спросите", "спросил",
    "спросила", "расскажи", "расскажите",
];

#[rustfmt::skip]
const TELLERS: &[&str] = &[
    "непонятно", "неизвестно", "неясно", "скажи", "скажите", "напиши", "напишите", "подскажи",
    "подскажите", "расскажи", "расскажите", "объясни", "объясните", "покажи", "покажите",
    "уточни", "уточните", "напомни", "напомните", "проверь", "проверьте", "расскажу", "напишу",
    "покажу", "узнаю", "уточню", "проверю", "посмотрю", "решим", "решу", "посмотрим",
];

#[rustfmt::skip]
const UNKNOWNS: &[&str] = &[
    "знаю", "знаем", "помню", "помним", "понимаю", "понимаем", "понял", "поняла", "скажу",
    "уверен", "уверена", "известно", "понятно", "ясно",
];

#[rustfmt::skip]
const QUESTION_LI: &[&str] = &[
    "можно", "нужно", "надо", "есть", "будет", "будут", "стоит", "возможно", "нужен", "нужна",
    "нужны", "готов", "готова", "готово", "готовы", "получится", "подходит", "подойдет", "подойдёт",
    "успеем", "могу", "можем", "можете", "можешь", "смогу", "сможем", "сможете", "сможешь",
    "работает", "работают", "действует", "правильно", "правда", "важно", "обязательно",
];
