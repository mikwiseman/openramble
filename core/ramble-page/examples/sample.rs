//! Writes a made-up recording as a page, to look at.
//!
//!     cargo run -p ramble-page --example sample -- PAGE.html [en|ru|he] [SOUND.m4a SECONDS] [bare]

use ramble_page::{render, Line, Recording, Words};
use std::{env, fs};

fn main() -> std::io::Result<()> {
    let given: Vec<String> = env::args().skip(1).collect();
    let language = given.get(1).map_or("en", String::as_str);
    let seconds = given
        .get(3)
        .and_then(|it| it.parse().ok())
        .unwrap_or(754.0_f64);
    let (title, when, talk, notes) = match language {
        "ru" => (
            "Планёрка про осенний выпуск",
            "вторник, 22 декабря 2026 г., 14:00 · 12 мин",
            RU,
            RU_NOTES,
        ),
        "he" => (
            "שיחה על גרסת הסתיו",
            "יום שלישי, 22 בדצמבר 2026, 14:00 · 12 דק׳",
            HE,
            HE_NOTES,
        ),
        _ => (
            "Weekly call about the autumn release",
            "Tuesday, December 22, 2026 at 2:00 PM · 12 min",
            EN,
            EN_NOTES,
        ),
    };
    let count = talk.len();
    let lines = talk
        .iter()
        .enumerate()
        .map(|(at, (speaker, text))| Line {
            speaker: (*speaker).to_owned(),
            start: seconds * at as f64 / count as f64,
            text: (*text).to_owned(),
        })
        .collect();
    let buckets = (seconds * 10.0) as usize;
    let loudness = (0..buckets)
        .map(|at| {
            let time = at as f64 / buckets as f64;
            let turn = (time * count as f64).fract();
            let swell = 0.55 + 0.3 * (time * 31.0).sin() * (time * 11.0).cos();
            let pause = if turn > 0.93 { 0.08 } else { 1.0 };
            (255.0 * swell * pause * (0.6 + 0.4 * (at as f64 * 1.7).sin().abs())) as u8
        })
        .collect();
    let english = Words {
        play: "Play".into(),
        pause: "Pause".into(),
        copy: "Copy text".into(),
        copied: "Copied".into(),
        missing: "Not recognized".into(),
        unfinished: None,
        field: "The recording, moment by moment".into(),
        made: "Made with Ramble, without the internet.".into(),
    };
    let sound = given.get(2).map(fs::read).transpose()?;
    let page = render(&Recording {
        language: language.into(),
        title: title.into(),
        when: when.into(),
        seconds,
        lines,
        loudness,
        notes: (!given.iter().any(|it| it == "bare")).then(|| notes.to_owned()),
        sound: given.get(2).filter(|_| sound.is_some()).map(|it| {
            if it.ends_with(".webm") {
                "audio/webm"
            } else {
                "audio/mp4"
            }
            .to_owned()
        }),
        words: english,
    });
    fs::write(&given[0], page.with(&sound.unwrap_or_default()))
}

type Talk = [(&'static str, &'static str)];

const EN: &Talk = &[
    ("Anna", "Let’s start with the release. The autumn version goes out on Thursday, and I would like to know what can still stop it."),
    ("Mark", "Two things. The search is ready, but the page for older phones still jumps when you open the keyboard. I need one more day for it."),
    ("Anna", "Is it safe to ship without that?"),
    ("Mark", "I would not. People see it in the first minute."),
    ("Anna", "Then we ship on Friday. I tell the shop today."),
    ("Lena", "From my side the pictures for the store are done, in nine languages. Someone should read the Greek ones, though. I can see that they are long, but not whether they are right."),
    ("Mark", ""),
    ("Anna", "I ask Nikos. He owes me a favour anyway."),
    ("Lena", "And the price stays as it is until January?"),
    ("Anna", "Yes. We said we would not touch it this year, and I would like us to be people who do what they said."),
    ("Mark", "Then I have nothing else. I write to you as soon as the keyboard stands still."),
];
const EN_NOTES: &str = "The autumn version goes out on **Friday**, a day later, so that the page stops jumping on older phones. [4:34]\n\n## To do\n- [ ] Mark: the keyboard on older phones, by Thursday [1:08]\n- [ ] Anna: tell the shop about Friday [4:34]\n- [ ] Anna: ask Nikos to read the Greek pictures [7:59]\n- [x] Lena: pictures for the store, nine languages\n\n## Decided\n- The price does not change before January [10:17]\n- No release without the keyboard fix [3:25]";
const RU: &Talk = &[
    ("Анна", "Начнём с выпуска. Осенняя версия выходит в четверг, и я хочу понять, что ещё может её остановить."),
    ("Марк", "Две вещи. Поиск готов, но на старых телефонах страница всё ещё прыгает, когда открывается клавиатура. Мне нужен ещё один день."),
    ("Анна", "Можно выпустить без этого?"),
    ("Марк", "Я бы не стал. Это видно в первую же минуту."),
    ("Анна", "Тогда выпускаем в пятницу. Магазину я скажу сегодня."),
    ("Лена", "Картинки для магазина готовы, на девяти языках. Только греческие кто-то должен прочитать."),
    ("Анна", "Попрошу Никоса."),
];
const RU_NOTES: &str = "Осенняя версия выходит в **пятницу**, на день позже: сначала страница должна перестать прыгать на старых телефонах. [7:11]\n\n## Сделать\n- [ ] Марк: клавиатура на старых телефонах, до четверга [1:47]\n- [ ] Анна: сказать магазину про пятницу [7:11]\n- [x] Лена: картинки для магазина";
const HE: &Talk = &[
    ("ענה", "נתחיל מהגרסה. גרסת הסתיו יוצאת ביום חמישי, ואני רוצה לדעת מה עוד יכול לעצור אותה."),
    ("מארק", "שני דברים. החיפוש מוכן, אבל בטלפונים ישנים הדף עדיין קופץ כשהמקלדת נפתחת. אני צריך עוד יום אחד."),
    ("ענה", "אז נוציא ביום שישי."),
];
const HE_NOTES: &str = "גרסת הסתיו יוצאת **ביום שישי**, יום אחד מאוחר יותר. [8:22]\n\n## לעשות\n- [ ] מארק: המקלדת בטלפונים ישנים [4:11]";
