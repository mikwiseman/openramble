//! Byte-for-byte Rust parity contract tests for the PR #202 Russian deterministic
//! text pipeline and correction learning modules.
//!
//! Mirrors the Swift test suites in `Packages/DictationCore/Tests/DictationCoreTests/`:
//! - `CyrillicLanguageTests`
//! - `YoRestorationTests`
//! - `DictionaryDeclensionTests` / `DictionaryInflectionFlagTests` /
//!   `DictionaryAmbiguityTests` / `DictionaryRussianWrittenFormTests`
//! - `RussianNumbersTests`
//! - `RussianAddressesTests`
//! - `SpokenPunctuationTests`
//! - `StarterDictionaryTests` / `StarterDictionaryBoostFlagTests`
//! - `TextPipelineContractTests` / `PipelineProvenanceTests`
//! - `CorrectionLearningTests` (all 20 scenarios, including Cyrillic brand casing)

use std::collections::HashSet;
use std::time::Instant;

use ramble_text::clean::PromptMode;
use ramble_text::context_gate::ContextAppCategory;
use ramble_text::correction_learning::{
    self, MAXIMUM_PROPOSALS_PER_CORRECTION, MAXIMUM_WORDS_PER_CORRECTION,
};
use ramble_text::cyrillic;
use ramble_text::dictionary::{self, DictionaryReplacement};
use ramble_text::phonetic;
use ramble_text::pipeline::TextPipeline;
use ramble_text::polish;
use ramble_text::punctuation;
use ramble_text::ru_address;
use ramble_text::ru_numbers;
use ramble_text::span;
use ramble_text::starter;
use ramble_text::yo;

/// Matches Swift's `DictionaryReplacements.apply(_:to:)`: exact pass followed by phonetic pass.
fn apply_dictionary(replacements: &[DictionaryReplacement], text: &str) -> String {
    let exact = dictionary::apply_exact(replacements, text);
    phonetic::apply(replacements, &exact, &[])
}

fn pairs(items: &[(&str, &str)]) -> Vec<DictionaryReplacement> {
    items
        .iter()
        .enumerate()
        .map(|(i, (spoken, written))| {
            DictionaryReplacement::new(format!("p-{i}"), *spoken, *written)
        })
        .collect()
}

// ---------------------------------------------------------------------------
// CyrillicLanguageTests
// ---------------------------------------------------------------------------

#[test]
fn cyrillic_tells_russian_from_ukrainian_and_bulgarian() {
    for russian in [
        "Встретимся в среду в три?",
        "Объявление в подъезде, съёмка в сверхъизысканном стиле.",
        "«Коммерсантъ» пишет об этом.",
        "Can we meet on Wednesday at three?",
        "",
    ] {
        assert!(
            !cyrillic::is_not_russian(russian),
            "expected Russian: {russian}"
        );
    }
    for other in [
        "Можемо зустрітися в середу о третій?",
        "Ще се видим в сряда.",
        "Това е черен котел.",
        "Отиваме към България със кола.",
        "Ў Мінску",
    ] {
        assert!(
            cyrillic::is_not_russian(other),
            "expected non-Russian: {other}"
        );
    }
}

#[test]
fn cyrillic_russian_stages_leave_other_languages_alone() {
    let pipeline = TextPipeline::default();
    for text in [
        "Можемо зустрітися в середу о третій?",
        "Това е черен котел за сто двадцять лева.",
        "Купив сто двадцять три яблука, кома, і пішов.",
    ] {
        assert_eq!(pipeline.process(text).text, text);
    }
}

// ---------------------------------------------------------------------------
// YoRestorationTests
// ---------------------------------------------------------------------------

#[test]
fn yo_writes_where_e_is_always_a_misspelling_and_is_idempotent() {
    let empty = HashSet::new();
    for (input, expected) in [
        (
            "Он пришел с зеленым чемоданом.",
            "Он пришёл с зелёным чемоданом.",
        ),
        ("Ее отчет готов.", "Её отчёт готов."),
        ("Нас ждет теплый прием.", "Нас ждёт тёплый приём."),
        ("Березы и клены желтые.", "Берёзы и клёны жёлтые."),
        ("Мы живем в Орле.", "Мы живём в Орле."),
        ("Ежик шел по лесу", "Ёжик шёл по лесу"),
        ("ЕЩЕ РАЗ", "ЕЩЁ РАЗ"),
        ("Артем придет завтра.", "Артём придёт завтра."),
        ("темно-зеленый (поделенное", "темно-зелёный (поделённое"),
    ] {
        assert_eq!(yo::restore(input, &empty), expected, "input: {input}");
        assert_eq!(
            yo::restore(expected, &empty),
            expected,
            "idempotent: {input}"
        );
    }
}

#[test]
fn yo_keeps_what_is_not_safe() {
    let empty = HashSet::new();
    for text in [
        "Все ещё идёт дождь.",
        "небо, все, берет",
        "артем придёт",
        "Напиши `еще` в коде.",
        "Hello world",
        "Можемо зустрітися в середу о третій?",
        "Това е черен котел.",
    ] {
        assert_eq!(yo::restore(text, &empty), text);
    }
    assert_eq!(
        yo::restore("Все еще идет дождь.", &empty),
        "Все ещё идёт дождь."
    );
}

#[test]
fn yo_keeps_taught_word_and_works_in_pipeline() {
    let taught = yo::taught_words(["Семенов"]);
    let empty = HashSet::new();
    assert_eq!(
        yo::restore("Позвони Семенову еще раз", &taught),
        "Позвони Семенову ещё раз"
    );
    assert_eq!(
        yo::restore("Позвони Семенову еще раз", &empty),
        "Позвони Семёнову ещё раз"
    );

    assert_eq!(
        TextPipeline::default().process("он пришел еще вчера").text,
        "Он пришёл ещё вчера"
    );
    let pipeline = TextPipeline::with_replacements(pairs(&[("семенов", "Семенов")]));
    assert_eq!(pipeline.process("семенов пришел").text, "Семенов пришёл");
}

// ---------------------------------------------------------------------------
// DictionaryDeclensionTests / InflectionFlag / Ambiguity / RussianWrittenForm
// ---------------------------------------------------------------------------

#[test]
fn dictionary_declension_single_word_short_i_plurals_and_phrases() {
    let release = pairs(&[("релиз", "release")]);
    assert_eq!(
        apply_dictionary(&release, "проверь релиз"),
        "проверь release"
    );
    assert_eq!(apply_dictionary(&release, "перед релизом"), "перед release");
    assert_eq!(apply_dictionary(&release, "после релиза"), "после release");
    assert_eq!(apply_dictionary(&release, "в релизе"), "в release");
    assert_eq!(apply_dictionary(&release, "к релизу"), "к release");

    let deploy = pairs(&[("деплой", "deploy")]);
    assert_eq!(
        apply_dictionary(&deploy, "запусти деплой"),
        "запусти deploy"
    );
    assert_eq!(apply_dictionary(&deploy, "после деплоя"), "после deploy");
    assert_eq!(
        apply_dictionary(&deploy, "готовимся к деплою"),
        "готовимся к deploy"
    );
    assert_eq!(apply_dictionary(&deploy, "перед деплоем"), "перед deploy");

    assert_eq!(
        apply_dictionary(&pairs(&[("докер", "Docker")]), "подними докеры"),
        "подними Docker"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("коммит", "commit")]), "три коммита назад"),
        "три commit назад"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("питон", "Python")]), "бэкенд на питоне"),
        "бэкенд на Python"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("даунтайм", "downtime")]), "без даунтайма"),
        "без downtime"
    );

    let pr = pairs(&[("пул реквест", "pull request")]);
    assert_eq!(
        apply_dictionary(&pr, "отправь пул реквест"),
        "отправь pull request"
    );
    assert_eq!(
        apply_dictionary(&pr, "жду пул реквеста"),
        "жду pull request"
    );
    assert_eq!(apply_dictionary(&pr, "в пул реквесте"), "в pull request");

    assert_eq!(
        apply_dictionary(&pairs(&[("код ревью", "code review")]), "сделай код  ревью"),
        "сделай code review"
    );
}

#[test]
fn dictionary_leaves_unrelated_short_and_latin_words_alone() {
    assert_eq!(
        apply_dictionary(&pairs(&[("релиз", "release")]), "религия"),
        "религия"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("билд", "build")]), "билдинг"),
        "билдинг"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("коммит", "commit")]), "коммитить"),
        "коммитить"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("докер", "Docker")]), "докерфайл"),
        "докерфайл"
    );

    assert_eq!(
        apply_dictionary(&pairs(&[("апи", "API")]), "апи отдаёт ответ"),
        "API отдаёт ответ"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("апи", "API")]), "апиной"),
        "апиной"
    );

    assert_eq!(
        apply_dictionary(&pairs(&[("swift", "Swift")]), "swifty"),
        "swifty"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("swift", "Swift")]), "пишем на swift"),
        "пишем на Swift"
    );
}

#[test]
fn dictionary_inflection_flag_and_serde_defaults() {
    let literal = vec![DictionaryReplacement {
        id: "lit-1".into(),
        spoken: "комет".into(),
        written: "commit".into(),
        inflects: false,
        no_acoustic_boost: false,
        allows_phonetic_matching: true,
    }];
    assert_eq!(
        apply_dictionary(&literal, "смотрели на комету"),
        "смотрели на комету"
    );
    assert_eq!(apply_dictionary(&literal, "сделай комет"), "сделай commit");

    let saved =
        r#"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","spoken":"релиз","written":"release"}]"#;
    let decoded: Vec<DictionaryReplacement> = serde_json::from_str(saved).unwrap();
    assert_eq!(decoded.len(), 1);
    assert!(decoded[0].inflects);
    assert!(!decoded[0].no_acoustic_boost);
    assert!(decoded[0].allows_phonetic_matching);
    assert_eq!(apply_dictionary(&decoded, "перед релизом"), "перед release");

    let original = vec![DictionaryReplacement {
        id: "lit-2".into(),
        spoken: "касса".into(),
        written: "Kassa".into(),
        inflects: false,
        no_acoustic_boost: true,
        allows_phonetic_matching: false,
    }];
    let json = serde_json::to_string(&original).unwrap();
    let restored: Vec<DictionaryReplacement> = serde_json::from_str(&json).unwrap();
    assert_eq!(restored, original);
}

#[test]
fn dictionary_russian_written_form_preserves_case_and_matches_yo_ye() {
    let surname = pairs(&[("шахназаров", "Шахназаров")]);
    assert_eq!(
        apply_dictionary(&surname, "передай шахназарову привет"),
        "передай Шахназарову привет"
    );
    assert_eq!(
        apply_dictionary(&surname, "шахназаров уже пришел"),
        "Шахназаров уже пришел"
    );
    assert_eq!(
        apply_dictionary(&surname, "письмо от шахназарова"),
        "письмо от Шахназарова"
    );

    let short_i = pairs(&[("андрей", "Андрей")]);
    assert_eq!(apply_dictionary(&short_i, "напиши андрею"), "напиши Андрею");
    assert_eq!(
        apply_dictionary(&short_i, "встреча с андреем"),
        "встреча с Андреем"
    );
    assert_eq!(
        apply_dictionary(&short_i, "андрей на связи"),
        "Андрей на связи"
    );

    assert_eq!(
        apply_dictionary(&pairs(&[("релиз", "release")]), "после релиза"),
        "после release"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("александр", "Саша")]), "позвони александру"),
        "позвони Саша"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("деплой", "Выкат")]), "после деплоя"),
        "после Выкат"
    );

    // Phonetic pass keeps Russian case endings too.
    assert_eq!(
        apply_dictionary(
            &pairs(&[("Шахназаров", "Шахназаров")]),
            "передай шахназараву привет"
        ),
        "передай Шахназарову привет"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("Андрей", "Андрей")]), "напиши ондрею"),
        "напиши Андрею"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("деплой", "deploy")]), "после диплоя"),
        "после deploy"
    );

    // Yo / ye equivalence in both directions.
    let semyon = pairs(&[("семён", "Семён")]);
    assert_eq!(
        apply_dictionary(&semyon, "позвони семену"),
        "позвони Семёну"
    );
    assert_eq!(
        apply_dictionary(&semyon, "семен на связи"),
        "Семён на связи"
    );
    assert_eq!(
        apply_dictionary(&pairs(&[("королев", "Королёв")]), "улица королёва"),
        "улица Королёва"
    );

    assert_eq!(
        apply_dictionary(&starter::developer(), "после мерджа запусти тесты"),
        "после merge запусти тесты"
    );
}

#[test]
fn dictionary_ambiguity_and_starter_dictionary_parity() {
    let dev = starter::developer();

    // Ordinary words stay untouched.
    assert_eq!(
        apply_dictionary(&dev, "встретимся в центре города"),
        "встретимся в центре города"
    );
    let shipped: HashSet<String> = dev.iter().map(|e| e.spoken.to_lowercase()).collect();
    for ordinary in ["питон", "редис", "докер", "бранч"] {
        assert!(
            !shipped.contains(ordinary),
            "ordinary word shipped: {ordinary}"
        );
    }

    // No self-replacements, every entry usable.
    for entry in &dev {
        assert_ne!(entry.spoken.to_lowercase(), entry.written.to_lowercase());
        assert!(!entry.spoken.trim().is_empty());
        assert!(!entry.written.trim().is_empty());
    }

    // Measured model outputs including mixed-script Voice 5 terms (commit 16781f2b).
    let pipeline = TextPipeline::with_replacements(dev.clone());
    assert_eq!(
        pipeline.process("Я открыл pull реквест в GitHub.").text,
        "Я открыл pull request в GitHub."
    );
    assert_eq!(
        pipeline.process("Открой экс-коуд и собери проект.").text,
        "Открой Xcode и собери проект."
    );
    assert_eq!(
        pipeline.process("Открой экскоуд и собери проект.").text,
        "Открой Xcode и собери проект."
    );
    assert_eq!(
        pipeline.process("Открой экскоут и собери проект.").text,
        "Открой Xcode и собери проект."
    );
    assert_eq!(pipeline.process("Пришли реквест.").text, "Пришли реквест.");

    assert_eq!(
        pipeline
            .process(
                "Проверяю диктовку. Нужно сделать пул реквест и запустить деплой через центри."
            )
            .text,
        "Проверяю диктовку. Нужно сделать pull request и запустить deploy через Sentry."
    );
    assert_eq!(
        pipeline.process("закинул пулреквест").text,
        "Закинул pull request"
    );
    assert_eq!(
        pipeline.process("закинул пул реквест").text,
        "Закинул pull request"
    );
    assert_eq!(
        pipeline.process("сделай эмит в branch").text,
        "Сделай commit в branch"
    );
    assert_eq!(pipeline.process("эмит событие").text, "Эмит событие");
    assert_eq!(
        pipeline.process("в апреле лапидарно").text,
        "В апреле лапидарно"
    );

    // Exact-only measured repair.
    let repair = dev
        .iter()
        .find(|e| e.spoken == "коутривью")
        .expect("коутривью entry must exist")
        .clone();
    assert!(!repair.allows_phonetic_matching);
    assert_eq!(
        apply_dictionary(std::slice::from_ref(&repair), "Сделай коутривью"),
        "Сделай code review"
    );
    assert_eq!(
        apply_dictionary(std::slice::from_ref(&repair), "Сделай каутревью"),
        "Сделай каутревью"
    );
}

// ---------------------------------------------------------------------------
// RussianNumbersTests
// ---------------------------------------------------------------------------

#[test]
fn russian_numbers_all_categories_and_idempotency() {
    let cases = [
        // Cardinals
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
        // Small numbers with units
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
        // Decimals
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
        // Times, dates, years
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
        // Ranges and codes
        ("Подожди десять пятнадцать минут.", "Подожди 10–15 минут."),
        (
            "Мой номер восемь девятьсот шестнадцать сто двадцать три сорок пять шестьдесят семь.",
            "Мой номер 8 916 123 45 67.",
        ),
        (
            "Код подтверждения четыре семь два девять.",
            "Код подтверждения 4729.",
        ),
        (
            "Индекс сто двадцать три четыреста пятьдесят шесть.",
            "Индекс 123 456.",
        ),
        (
            "Номер заказа пятьсот пять пятьсот пять.",
            "Номер заказа 505 505.",
        ),
        ("Пин код ноль ноль семь три.", "Пин код 0073."),
        // Ordinals and signs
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
        (
            "Нужны страницы двенадцать и три, а также пятнадцать.",
            "Нужны страницы 12 и 3, а также 15.",
        ),
    ];
    for (input, expected) in cases {
        assert_eq!(ru_numbers::write(input), expected, "input: {input}");
        assert_eq!(ru_numbers::write(expected), expected, "idempotent: {input}");
    }

    for unchanged in [
        "Созвон завтра в девять.",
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
        assert_eq!(
            ru_numbers::write(unchanged),
            unchanged,
            "unchanged: {unchanged}"
        );
    }

    let pipeline = TextPipeline::default();
    assert_eq!(
        pipeline.process("подожди десять пятнадцать минут").text,
        "Подожди 10–15 минут"
    );
    assert_eq!(
        pipeline
            .process("скидка двадцать процентов до первого января")
            .text,
        "Скидка 20% до 1 января"
    );
}

// ---------------------------------------------------------------------------
// RussianAddressesTests
// ---------------------------------------------------------------------------

#[test]
fn russian_addresses_emails_links_handles_and_guards() {
    for (input, expected) in [
        (
            "Напиши на почту анна собака джимейл точка ком.",
            "Напиши на почту anna@gmail.com.",
        ),
        (
            "Мой адрес иван точка петров собака яндекс точка ру",
            "Мой адрес ivan.petrov@yandex.ru",
        ),
        (
            "Мой адрес иван.петров собака яндекс.ру",
            "Мой адрес ivan.petrov@yandex.ru",
        ),
        (
            "Резюме на эйчар собака компания .ру",
            "Резюме на hr@kompaniya.ru",
        ),
        (
            "Почта мик нижнее подчёркивание вайзман собака гмейл точка ком",
            "Почта mik_vayzman@gmail.com",
        ),
        ("Пиши на саппорт собакаэпл.ком", "Пиши на support@apple.com"),
        (
            "Пиши на инфо собака мейл точка нет",
            "Пиши на info@mail.net",
        ),
        ("Сайт называется Озон точка ру", "Сайт называется ozon.ru"),
        ("Сайт называется озон.ру.", "Сайт называется ozon.ru."),
        (
            "Документация на докс точка питон точка орг",
            "Документация на docs.python.org",
        ),
        (
            "Открой гитхаб точка ком слэш опенрамбл",
            "Открой github.com/openramble",
        ),
        (
            "Открой https двоеточие слэш слэш гугл точка ком",
            "Открой https://google.com",
        ),
        (
            "Сервер на локалхост двоеточие 3000 слэш апи",
            "Сервер на localhost:3000/api",
        ),
        ("Сервер на локахост: 3000.", "Сервер на localhost:3000."),
        (
            "Адрес 192.168.1.20 двоеточие 8080",
            "Адрес 192.168.1.20:8080",
        ),
        ("Зайди на президент точка рф", "Зайди на президент.рф"),
        (
            "Мой ник в телеграме собака мик.",
            "Мой ник в телеграме @mik.",
        ),
        ("Ник собака мик подчёркивание вайзман", "Ник @mik_vayzman"),
    ] {
        assert_eq!(ru_address::write(input), expected, "input: {input}");
    }

    for unchanged in [
        "Это точка ру.",
        "Моя собака лает.",
        "Начальная точка из списка.",
        "Я сказал точка нет.",
        "Сайт точка ру",
        "Собака мик пришла домой.",
        "Пришли сюда собака",
        "Сервер на локалхост",
        "Напиши `озон точка ру` в коде",
        "Купив на озон точка ру, і все.",
        "Send it to anna at gmail.com",
    ] {
        assert_eq!(
            ru_address::write(unchanged),
            unchanged,
            "unchanged: {unchanged}"
        );
    }

    let pipeline = TextPipeline::default();
    assert_eq!(
        pipeline
            .process("мой адрес иван точка Петров собака яндекс точка ру")
            .text,
        "Мой адрес ivan.petrov@yandex.ru"
    );
    assert_eq!(
        pipeline
            .process("сервер запущен на локалхост двоеточие 3000")
            .text,
        "Сервер запущен на localhost:3000"
    );
}

// ---------------------------------------------------------------------------
// SpokenPunctuationTests
// ---------------------------------------------------------------------------

#[test]
fn spoken_punctuation_marks_line_breaks_guards_and_pipeline() {
    for (input, expected) in [
        (
            "Привет запятая как дела вопросительный знак",
            "Привет, как дела?",
        ),
        (
            "Привет, запятая, как дела? Вопросительный знак.",
            "Привет, как дела?",
        ),
        (
            "Привет, запятая. Как дело вопросительный знак?",
            "Привет, как дело?",
        ),
        (
            "Купить двоеточие молоко запятая хлеб запятая сыр",
            "Купить: молоко, хлеб, сыр",
        ),
        (
            "Это важно восклицательный знак. Спасибо",
            "Это важно! Спасибо",
        ),
        (
            "Смотри открыть скобку приложение закрыть скобку",
            "Смотри (приложение)",
        ),
        (
            "Он сказал: открыть кавычки \"привет\", закрыть кавычки.",
            "Он сказал: «привет»",
        ),
        ("Москва тире столица России", "Москва — столица России"),
        ("Привет точка как дела", "Привет точка как дела"),
        ("Привет точка Как дела", "Привет. Как дела"),
        ("Один запятая два запятая три", "Один, два, три"),
        ("Подожди многоточие ладно", "Подожди… ладно"),
        ("Первое точка с запятой второе", "Первое; второе"),
    ] {
        assert_eq!(
            punctuation::apply(input, PromptMode::Verbatim, ContextAppCategory::General),
            expected,
            "input: {input}"
        );
    }

    let lines = "Первый пункт точка новая строка второй пункт";
    assert_eq!(
        punctuation::apply(lines, PromptMode::Prose, ContextAppCategory::General),
        "Первый пункт.\nВторой пункт"
    );
    assert_eq!(
        punctuation::apply(lines, PromptMode::Verbatim, ContextAppCategory::General),
        "Первый пункт. Новая строка второй пункт"
    );
    assert_eq!(
        punctuation::apply(
            "Итоги точка новый абзац дальше",
            PromptMode::Prose,
            ContextAppCategory::General
        ),
        "Итоги.\n\nДальше"
    );

    for unchanged in [
        "Здесь нужна запятая",
        "Запятая перед что не нужна.",
        "С моей точки зрения это верно.",
        "Это конечная точка",
        "Ну и точка.",
        "Мой адрес яндекс точка ру",
        "Поставь вопросительный знак в конце",
        "Это важный восклицательный знак.",
        "два запятая три",
        "он сказал открыть кавычки привет закрыть кавышки",
        "закрыть скобку",
        "Запятая",
        "Напиши `запятая` в коде",
    ] {
        assert_eq!(
            punctuation::apply(unchanged, PromptMode::Prose, ContextAppCategory::General),
            unchanged,
            "unchanged: {unchanged}"
        );
    }

    assert_eq!(
        punctuation::apply(
            "Привет запятая мир",
            PromptMode::Prose,
            ContextAppCategory::Terminal
        ),
        "Привет запятая мир"
    );
    assert_eq!(
        punctuation::apply(
            "Привет запятая мир",
            PromptMode::Prose,
            ContextAppCategory::CodeEditor
        ),
        "Привет запятая мир"
    );

    let pipeline = TextPipeline::default();
    assert_eq!(
        pipeline
            .process("привет запятая как дела вопросительный знак")
            .text,
        "Привет, как дела?"
    );
    assert_eq!(
        pipeline.process("рост три запятая пять процента").text,
        "Рост 3,5%"
    );
}

// ---------------------------------------------------------------------------
// TextPipelineContractTests & PipelineProvenanceTests
// ---------------------------------------------------------------------------

#[test]
fn pipeline_contract_spans_stage_boundaries_and_provenance() {
    let dict = vec![
        DictionaryReplacement {
            id: "c-1".into(),
            spoken: "поуст герз".into(),
            written: "Postgres".into(),
            inflects: false,
            no_acoustic_boost: false,
            allows_phonetic_matching: true,
        },
        DictionaryReplacement {
            id: "c-2".into(),
            spoken: "сентри".into(),
            written: "Sentry".into(),
            inflects: false,
            no_acoustic_boost: false,
            allows_phonetic_matching: true,
        },
    ];
    let pipeline = TextPipeline::with_replacements(dict.clone());

    let corpus = [
        "правь TextPipeline.Output прямо сейчас",
        "смотри `сентри` и просто сентри",
        "лежит в /Users/mik/сентри/log точно",
        "запусти `swift  test` с --dry-run",
        "открой /etc/hosts, потом AppState.shared",
        "onTextInserted сработал, а поуст герз нет",
        "зайди на https://wai.computer/openramble/ now",
    ];
    for text in corpus {
        let exact = dictionary::apply_exact(&dict, text);
        let after_dict = phonetic::apply(&dict, &exact, &span::detect(&exact));
        let expected: Vec<String> = span::detect(&after_dict)
            .into_iter()
            .map(|s| s.text)
            .collect();
        let actual: Vec<String> = pipeline
            .run(text)
            .provenance
            .spans
            .into_iter()
            .map(|s| s.text)
            .collect();
        assert_eq!(expected, actual, "spans must survive: {text}");
    }

    let run = pipeline.run("правь TextPipeline.Output и /etc/hosts");
    assert_eq!(
        span::detect(&run.provenance.final_text),
        run.provenance.spans
    );

    // Command stripped before dictionary.
    let terms = vec![DictionaryReplacement {
        id: "cmd-1".into(),
        spoken: "строка".into(),
        written: "line".into(),
        inflects: false,
        no_acoustic_boost: false,
        allows_phonetic_matching: true,
    }];
    let out = TextPipeline::with_replacements(terms).process("пиши сюда с новой строки");
    assert!(!out.text.contains("line"));

    // Provenance checkpoint before cosmetics.
    let prov = TextPipeline::default().run("привет   мир").provenance;
    assert_eq!(prov.after_dictionary, "привет   мир");
    assert_eq!(prov.final_text, "Привет мир");

    // Typography fold before polisher.
    assert_eq!(
        TextPipeline::default()
            .process("два\u{00A0}\u{00A0}слова")
            .text,
        "Два слова"
    );

    // Newline materializes after polish.
    let nl = TextPipeline::default().process("привет с новой строки");
    assert!(nl.text.ends_with('\n'));
    assert!(nl.command.is_none());
    assert_eq!(polish::polish(&nl.text), "Привет");

    // `process` == `run().output`.
    for text in ["открой поуст герз", "правь Foo.Bar", "", "с новой строки"]
    {
        assert_eq!(pipeline.process(text), pipeline.run(text).output);
    }

    // Empty input stays empty.
    let empty_run = TextPipeline::default().run("");
    assert_eq!(empty_run.output.text, "");
    assert!(empty_run.provenance.spans.is_empty());

    // Provenance Display leaks no dictated text.
    let secret = "совершенно секретная фраза";
    let described = format!("{}", TextPipeline::default().run(secret).provenance);
    assert!(!described.contains("секретная"));
    assert!(!described.contains(secret));
    assert!(described.contains("chars"));

    // Provenance produced regardless of toggles.
    for allow_return in [true, false] {
        for phonetic_on in [true, false] {
            let p = TextPipeline {
                replacements: starter::developer(),
                allow_press_return_command: allow_return,
                phonetic_matching: phonetic_on,
                ..Default::default()
            };
            assert!(!p
                .run("надо сделать деплой")
                .provenance
                .final_text
                .is_empty());
        }
    }
}

// ---------------------------------------------------------------------------
// CorrectionLearningTests (all 20 Swift scenarios)
// ---------------------------------------------------------------------------

#[test]
fn correction_learning_scenarios_001_to_010() {
    // 001: Cyrillic -> Latin term
    let p = correction_learning::propose(
        "Открой поуст герз и проверь индексы.",
        "Открой Postgres и проверь индексы.",
        &[],
        &[],
    );
    assert_eq!(
        p.iter().map(|r| r.spoken.as_str()).collect::<Vec<_>>(),
        ["поуст герз"]
    );
    assert_eq!(
        p.iter().map(|r| r.written.as_str()).collect::<Vec<_>>(),
        ["Postgres"]
    );

    // 002: ordinary Russian edit rejected
    assert!(correction_learning::propose(
        "Сделай это быстро и аккуратно.",
        "Сделай это быстрее и аккуратно.",
        &[],
        &[],
    )
    .is_empty());

    // 003: Latin brand casing
    let p = correction_learning::propose(
        "Загрузи в github ветку.",
        "Загрузи в GitHub ветку.",
        &[],
        &[],
    );
    assert_eq!(
        p.iter().map(|r| r.spoken.as_str()).collect::<Vec<_>>(),
        ["github"]
    );
    assert_eq!(
        p.iter().map(|r| r.written.as_str()).collect::<Vec<_>>(),
        ["GitHub"]
    );

    // 004: existing entry skipped
    let existing = pairs(&[("поуст герз", "Postgres")]);
    assert!(correction_learning::propose(
        "Открой поуст герз сейчас.",
        "Открой Postgres сейчас.",
        &existing,
        &[],
    )
    .is_empty());

    // 005: two corrections in one edit
    let p = correction_learning::propose(
        "Скинь пул реквест в гит хаб.",
        "Скинь pull request в GitHub.",
        &[],
        &[],
    );
    assert_eq!(p.len(), 2);
    assert_eq!(
        (p[0].spoken.as_str(), p[0].written.as_str()),
        ("пул реквест", "pull request")
    );
    assert_eq!(
        (p[1].spoken.as_str(), p[1].written.as_str()),
        ("гит хаб", "GitHub")
    );

    // 006: deletion only -> no proposal
    assert!(correction_learning::propose(
        "Ну вот сделай это сейчас.",
        "Сделай это сейчас.",
        &[],
        &[],
    )
    .is_empty());

    // 007: empty / identical
    assert!(correction_learning::propose("", "", &[], &[]).is_empty());
    assert!(
        correction_learning::propose("Один и тот же текст.", "Один и тот же текст.", &[], &[],)
            .is_empty()
    );

    // 008: Latin -> Latin ordinary speech edits rejected
    for (orig, edit) in [
        ("please send me the file", "please send me a file"),
        ("the quick brown fox jumps", "the slow brown fox jumps"),
        ("I went to the store today", "I ran to the store today"),
    ] {
        assert!(
            correction_learning::propose(orig, edit, &[], &[]).is_empty(),
            "speech edit must not learn: {orig} -> {edit}"
        );
    }

    // 009: rejected edit does not corrupt subsequent pipeline runs
    let learned =
        correction_learning::propose("please send me the file", "please send me a file", &[], &[]);
    assert_eq!(
        TextPipeline::with_replacements(learned)
            .process("The report is on the desk")
            .text,
        "The report is on the desk"
    );

    // 010: sentence-start capitalization swap rejected
    assert!(correction_learning::propose(
        "The file is ready. the build passed.",
        "the file is ready. The build passed.",
        &[],
        &[],
    )
    .is_empty());
}

#[test]
fn correction_learning_scenarios_011_to_020() {
    // 011: single-character Latin replacement rejected
    assert!(correction_learning::propose("привет мир", "привет a", &[], &[]).is_empty());

    // 012: interior uppercase in Latin brand names
    for (spoken, written) in [("api", "API"), ("iphone", "iPhone"), ("mac os", "macOS")] {
        let p = correction_learning::propose(
            &format!("open {spoken} now"),
            &format!("open {written} now"),
            &[],
            &[],
        );
        assert_eq!(
            p.iter().map(|r| r.written.as_str()).collect::<Vec<_>>(),
            [written]
        );
    }

    // 013: duplicate edits collapsed to one proposal
    let p = correction_learning::propose(
        "открой сентри и закрой сентри",
        "открой Sentry и закрой Sentry",
        &[],
        &[],
    );
    assert_eq!(p.len(), 1);
    assert_eq!(p[0].spoken, "сентри");

    // 014: > maximum proposals rejects the whole edit
    let mut orig40 = String::new();
    let mut edit40 = String::new();
    for i in 0..40 {
        orig40.push_str(&format!("слово{i} sep "));
        edit40.push_str(&format!("Term{i}X sep "));
    }
    assert!(correction_learning::propose(&orig40, &edit40, &[], &[]).is_empty());

    // 015: exactly maximum proposals succeeds
    let mut orig5 = String::new();
    let mut edit5 = String::new();
    for i in 0..MAXIMUM_PROPOSALS_PER_CORRECTION {
        orig5.push_str(&format!("термин{i} sep "));
        edit5.push_str(&format!("Term{i}X sep "));
    }
    assert_eq!(
        correction_learning::propose(&orig5, &edit5, &[], &[]).len(),
        MAXIMUM_PROPOSALS_PER_CORRECTION
    );

    // 016: Cyrillic -> Cyrillic non-brand edit rejected
    assert!(correction_learning::propose(
        "Мы посмотрели в сентри вчера.",
        "Мы посмотрели в центре вчера.",
        &[],
        &[],
    )
    .is_empty());

    // 017: 6000-word DoS ceiling returns empty immediately
    let mut orig6k = String::new();
    let mut edit6k = String::new();
    for i in 0..6000 {
        orig6k.push_str(&format!("слово{i} "));
        if i == 0 {
            edit6k.push_str("GitHub ");
        } else {
            edit6k.push_str(&format!("слово{i} "));
        }
    }
    let started = Instant::now();
    assert!(correction_learning::propose(&orig6k, &edit6k, &[], &[]).is_empty());
    assert!(started.elapsed().as_secs_f64() < 2.0);

    // 018: exact 400-word ceiling passes; 401 words returns empty
    let make_long = |words: usize| {
        let mut o = String::new();
        let mut e = String::new();
        for i in 0..words {
            o.push_str(&format!("слово{i} "));
            if i == 0 {
                e.push_str("GitHub ");
            } else {
                e.push_str(&format!("слово{i} "));
            }
        }
        correction_learning::propose(&o, &e, &[], &[])
    };
    let at_cap = make_long(MAXIMUM_WORDS_PER_CORRECTION);
    assert_eq!(
        at_cap
            .iter()
            .map(|r| r.written.as_str())
            .collect::<Vec<_>>(),
        ["GitHub"]
    );
    assert!(make_long(MAXIMUM_WORDS_PER_CORRECTION + 1).is_empty());

    // 019: PR #202 Cyrillic brand register
    for (spoken, written) in [
        ("ржд", "РЖД"),
        ("вконтакте", "ВКонтакте"),
        ("т-банк", "Т-Банк"),
    ] {
        let p = correction_learning::propose(
            &format!("напиши в {spoken} завтра"),
            &format!("напиши в {written} завтра"),
            &[],
            &[],
        );
        assert_eq!(
            p.iter().map(|r| r.spoken.as_str()).collect::<Vec<_>>(),
            [spoken]
        );
        assert_eq!(
            p.iter().map(|r| r.written.as_str()).collect::<Vec<_>>(),
            [written]
        );
    }

    // 020: initial Cyrillic capital alone is not a brand signal
    assert!(correction_learning::propose(
        "мы были в москве вчера",
        "мы были в Москве вчера",
        &[],
        &[],
    )
    .is_empty());
}
