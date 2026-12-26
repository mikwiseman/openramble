use ramble_text::correction_learning::propose;
use ramble_text::dictionary::{apply_exact, DictionaryReplacement};
use ramble_text::TextPipeline;

#[test]
fn short_rules_preserve_ordinary_words_and_only_repair_the_term() {
    for (spoken, written, input, expected) in [
        (
            "I",
            "AI",
            "I think I'll build an I model.",
            "I think I'll build an AI model.",
        ),
        (
            "it",
            "IT",
            "Ask the it team to fix it.",
            "Ask the IT team to fix it.",
        ),
        (
            "us",
            "US",
            "Tell us about the us market.",
            "Tell us about the US market.",
        ),
        (
            "по",
            "ПО",
            "Идём по плану нового по.",
            "Идём по плану нового ПО.",
        ),
        ("и", "ИИ", "Я и ты.", "Я и ты."),
        ("x", "Ex", "x-ray and x.y", "x-ray and x.y"),
        ("open a", "OpenAI", "open a file", "OpenAI file"),
    ] {
        let entry = DictionaryReplacement::new("", spoken, written);
        assert_eq!(apply_exact(&[entry], input), expected);
    }
}

#[test]
fn stored_phrases_check_each_occurrence_even_with_fuzzy_matching() {
    for (spoken, written, input, expected) in [
        (
            "the I",
            "the AI",
            "the I in ITEM and the I model",
            "the I in ITEM and the AI model",
        ),
        ("это I", "это AI", "это I think", "это I think"),
        ("это I", "это AI Lab", "это I think", "это I think"),
        (
            "I think",
            "AI think",
            "Well, I think so.",
            "Well, I think so.",
        ),
        (
            "чтобы",
            "Chtoby",
            "Сделай штобы работало.",
            "Сделай штобы работало.",
        ),
    ] {
        let pipeline = TextPipeline {
            replacements: vec![DictionaryReplacement::new("", spoken, written)],
            ..Default::default()
        };
        assert_eq!(pipeline.run(input).provenance.after_dictionary, expected);
    }
}

#[test]
fn edits_never_teach_a_bare_pronoun() {
    assert!(propose("I think so.", "AI think so.", &[], &[]).is_empty());
    let learned = propose("We built an I model.", "We built an AI model.", &[], &[]);
    assert_eq!(learned.len(), 1);
    assert_eq!(learned[0].spoken, "an I");
    assert_eq!(learned[0].written, "an AI");
    assert_eq!(
        apply_exact(&learned, "I built an I model."),
        "I built an AI model."
    );
}

#[test]
fn spelled_letters_and_assistants() {
    let pipeline = TextPipeline::with_replacements(vec![DictionaryReplacement::new("", "I", "AI")]);
    for (heard, written) in [
        (
            "We build a i. based tools with them.",
            "We build AI based tools with them.",
        ),
        ("Ask the I assistant.", "Ask the AI assistant."),
        ("Put it by i assistants.", "Put it by AI assistants."),
        ("Look in my i. s. version.", "Look in my i. s. version."),
        ("Am I assistant coach now?", "Am I assistant coach now?"),
    ] {
        assert_eq!(pipeline.run(heard).output.text, written);
    }
}

#[test]
fn the_term_pass_respects_the_dictionary_guard() {
    let mut pipeline = TextPipeline::with_replacements(vec![
        DictionaryReplacement::new("", "the it", "the IT"),
        DictionaryReplacement::new("", "the us", "the US"),
    ]);
    pipeline.context.use_built_in_pack = true;
    let text = "Skip the it depends answer and the us versus them talk.";
    assert_eq!(pipeline.run(text).output.text, text);
    assert_eq!(
        pipeline
            .run("Ask the it team about the us market.")
            .output
            .text,
        "Ask the IT team about the US market."
    );
}

#[test]
fn letters_belong_to_their_words() {
    let entry = DictionaryReplacement::new("", "the I", "the AI");
    for (heard, written) in [
        ("Remove the I from IT.", "Remove the I from IT."),
        ("The I of API.", "The I of API."),
        ("Try the I from IWA.", "Try the AI from IWA."),
        (
            "Remove the I from our list.",
            "Remove the AI from our list.",
        ),
    ] {
        assert_eq!(apply_exact(std::slice::from_ref(&entry), heard), written);
    }
}

#[test]
fn deletion_entries_preserve_idioms_and_grammar() {
    for (word, heard, written) in [
        ("ну", "Выбери ну сегодня.", "Выбери  сегодня."),
        ("ээ", "Это ээ ээ важно.", "Это   важно."),
        ("uh", "Try uh uh again.", "Try   again."),
        ("uh", "Try, uh, again.", "Try, uh, again."),
        ("ну", "Ну и ну!", "Ну и ну!"),
        ("ну", "Да ну его.", "Да ну его."),
        ("ну", "Ну, выбери сегодня.", "Ну, выбери сегодня."),
        ("не", "Он не пришёл.", "Он не пришёл."),
    ] {
        let entry = DictionaryReplacement::new("", word, "");
        assert_eq!(apply_exact(&[entry], heard), written);
    }
}
