use ramble_text::clean::PromptMode;
use ramble_text::context_gate::{ContextAppCategory, DictationContext};
use ramble_text::tone::ToneProfile;
use ramble_text::{dictionary::DictionaryReplacement, TextPipeline, VoiceSnippet};

#[test]
fn restores_missing_marks_in_short_russian_dictations() {
    let path = TextPipeline::default();
    for (said, expected) in [
        (
            "Проверь. пожалуйста финальную версию",
            "Проверь, пожалуйста, финальную версию",
        ),
        ("пожалуйста позвони завтра", "Пожалуйста, позвони завтра"),
        ("передайте, пожалуйста счёт", "Передайте, пожалуйста, счёт"),
        ("отмените заказ пожалуйста", "Отмените заказ, пожалуйста"),
        (
            "да спасибо я уже разобрался",
            "Да, спасибо, я уже разобрался",
        ),
        ("спасибо что предупредил", "Спасибо, что предупредил"),
        ("Дима посмотри мой макет", "Дима, посмотри мой макет"),
        ("привет Аня ты уже в офисе", "Привет, Аня, ты уже в офисе"),
        (
            "Доктор подскажите по анализам",
            "Доктор, подскажите по анализам",
        ),
        ("я думаю что мы успеем", "Я думаю, что мы успеем"),
        ("напиши если сможешь", "Напиши, если сможешь"),
        (
            "позвони когда будешь свободен",
            "Позвони, когда будешь свободен",
        ),
        ("Во сколько приедет курьер.", "Во сколько приедет курьер?"),
        ("есть ли свободное время", "Есть ли свободное время?"),
        (
            "почему не открывается ссылка",
            "Почему не открывается ссылка?",
        ),
        ("как дела", "Как дела?"),
        ("позвони сергею после обеда", "Позвони Сергею после обеда"),
        ("муж андрей тоже заболел", "Муж Андрей тоже заболел"),
        ("Привет. аня ты уже в офисе", "Привет, Аня, ты уже в офисе"),
        ("привет саша как дела", "Привет, Саша, как дела?"),
        (
            "ты знаешь что он уже приехал",
            "Ты знаешь, что он уже приехал",
        ),
        ("почему ты не знаешь ответ", "Почему ты не знаешь ответ?"),
        ("кто не пришёл на встречу", "Кто не пришёл на встречу?"),
        (
            "Сообщите мне пожалуйста когда будут готовы результаты анализов",
            "Сообщите мне, пожалуйста, когда будут готовы результаты анализов",
        ),
    ] {
        let result = path.process(said).text;
        assert_eq!(result, expected, "{said}");
        assert_eq!(path.process(&result).text, result, "{said}");
    }
    let chat = TextPipeline {
        mode: PromptMode::Prose,
        tone_profile: Some(ToneProfile::Casual),
        ..Default::default()
    };
    assert_eq!(
        chat.process("Во сколько приедет курьер.").text,
        "Во сколько приедет курьер?"
    );
}

#[test]
fn keeps_subjects_lists_and_ambiguous_phrases() {
    let path = TextPipeline::default();
    for text in [
        "Оля уже проверила файл.",
        "Доктор назначил таблетки.",
        "Катя и Максим ждут ответ.",
        "Передай Саше документ.",
        "Купи молоко, сыр и хлеб.",
        "Вариант а или б.",
        "Витамин а нужен всем.",
        "Есть одно но.",
        "Ты что делаешь?",
        "Скажи что угодно.",
        "Я только что пришёл.",
        "Ты когда приедешь?",
        "Даже если поздно.",
        "Спасибо Саше за помощь.",
        "Спасибо большое за ответ.",
        "Слово пожалуйста пишется так.",
        "Вряд ли успеем.",
        "Где тонко там и рвётся.",
        "Кто ищет тот найдёт.",
        "Когда приедешь позвони.",
        "Как красиво.",
        "Сколько раз просил.",
        "Можно сделать проще.",
        "Нет света в офисе.",
        "Купи семена томатов.",
        "У меня болят кости.",
        "Проверь please этот файл.",
        "Проверь пожалуйста README.",
        "Напиши `пожалуйста` в коде.",
        "Скажи «пожалуйста» ещё раз.",
        "Проверь пожалуйста цей звіт.",
        "Знаешь что давай завтра.",
        "Знаете что хватит уже.",
        "Знаешь что, давай завтра.",
        "Куда он делся не знаю.",
        "Кто это не помню.",
        "Где не помню.",
        "Почему так не понимаю.",
        "Сколько стоит не скажу.",
        "Во сколько приедет не знаю.",
        "Что лучше непонятно.",
        "Можно ли не уверен.",
        "Кто придёт напишите мне.",
        "Куда поедем решим завтра.",
        "Где мой заказ!",
        "Скажи пожалуйста как мне лучше сделать это завтра утром",
    ] {
        assert_eq!(path.process(text).text, text);
    }
}

#[test]
fn saved_text_spoken_marks_and_code_take_precedence() {
    let plain = "Проверь пожалуйста";
    for app_category in [ContextAppCategory::Terminal, ContextAppCategory::CodeEditor] {
        let path = TextPipeline {
            context: DictationContext {
                app_category,
                ..Default::default()
            },
            ..Default::default()
        };
        assert_eq!(path.process(plain).text, plain);
    }
    for profile in [ToneProfile::Literal, ToneProfile::CodeTerminal] {
        let path = TextPipeline {
            tone_profile: Some(profile),
            ..Default::default()
        };
        assert_eq!(path.process(plain).text, plain);
    }
    let snippet = |trigger: &str, expansion: &str| VoiceSnippet {
        id: trigger.into(),
        trigger: trigger.into(),
        expansion: expansion.into(),
    };
    let saved = TextPipeline {
        replacements: vec![DictionaryReplacement::new("one", "псевдоним", "иван")],
        snippets: vec![
            snippet("мой ответ", plain),
            snippet("проверь пожалуйста", "Готово"),
        ],
        ..Default::default()
    };
    assert_eq!(saved.process("мой ответ").text, plain);
    assert_eq!(saved.process(plain).text, "Готово");
    assert_eq!(saved.process("пишет псевдоним").text, "Пишет иван");
    assert_eq!(saved.process("пишет иван").text, "Пишет иван");
    assert_eq!(saved.process("как дела точка").text, "Как дела.");
}
