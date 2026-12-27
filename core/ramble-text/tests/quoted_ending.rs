use ramble_text::{TextPipeline, TrailingCommand};

fn assert_draft(said: &str, ending: &str) {
    let mut path = TextPipeline::default();
    let draft = path.process(said).text;
    assert!(
        draft.to_lowercase().contains(&ending.to_lowercase()),
        "{said}"
    );
    path.allow_press_return_command = true;
    let result = path.process(said);
    assert_eq!(result.command, None, "{said}");
    assert_eq!(result.text, draft, "{said}");
}

#[test]
fn a_missing_closing_quote_keeps_the_command_as_words() {
    for (said, ending) in [
        ("Quote this: “Plan. Send it.", "Send it"),
        ("Запиши дословно: «План. Отправь.", "Отправь"),
        ("She wrote \"Plan. Press enter.", "Press enter"),
        ("She wrote ‘Plan. Send it.", "Send it"),
        ("Она написала «It’s ready. Send it.", "Send it"),
    ] {
        assert_draft(said, ending);
    }
}

#[test]
fn cleanup_cannot_release_a_command_in_an_open_quote() {
    assert_draft("She wrote “Plan. Um, send it.", "send it");
    assert_draft("Она написала «План. Эм, отправь.", "отправь");
}

#[test]
fn a_literal_instruction_can_end_just_before_the_quoted_words() {
    assert_draft("Quote this. Send it.", "Send it");
    assert_draft("Запиши дословно. Отправь.", "Отправь");
}

#[test]
fn balanced_quotes_keep_command_words_in_the_draft() {
    for (said, ending) in [
        ("Quote this: “Plan. Send it.”", "Send it"),
        ("Запиши дословно: «План. Отправь».", "Отправь"),
        ("She wrote “Ready.” Send it.", "Send it"),
        ("He wrote: Press enter.", "Press enter"),
        ("She asked. Send it?", "Send it"),
    ] {
        assert_draft(said, ending);
    }
}

#[test]
fn a_finished_quote_or_apostrophe_does_not_claim_a_later_command() {
    let path = TextPipeline {
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    for said in [
        "Ready? Send it.",
        "It’s ready. Send it.",
        "I don't agree. Press enter.",
        "James' report is ready. Send it.",
        "Use a 27\" monitor. Send it.",
        "She wrote “Ready”. Send it.",
        "She wrote \"Ready\". Press enter.",
        "Она написала «Готово». Отправь.",
        "Quote this price for Monday. Send it.",
        "Quote this: “Plan”. Send it.",
        "Draft. Um, send it.",
    ] {
        assert_eq!(
            path.process(said).command,
            Some(TrailingCommand::PressReturn),
            "{said}"
        );
    }
}
