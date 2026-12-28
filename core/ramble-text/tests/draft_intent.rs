use ramble_text::{dictionary::DictionaryReplacement, TextPipeline, TrailingCommand, VoiceSnippet};

fn enabled() -> TextPipeline {
    TextPipeline {
        allow_press_return_command: true,
        ..TextPipeline::default()
    }
}

fn snippet(trigger: &str, expansion: &str) -> VoiceSnippet {
    VoiceSnippet {
        id: trigger.into(),
        trigger: trigger.into(),
        expansion: expansion.into(),
    }
}

fn assert_held(path: &TextPipeline, said: &str, retained: &str) {
    let mut disabled = path.clone();
    disabled.allow_press_return_command = false;
    let draft = disabled.process(said);
    assert!(
        draft.text.to_lowercase().contains(&retained.to_lowercase()),
        "{said}: {draft:?}"
    );
    let result = path.process(said);
    assert_eq!(result.command, None, "{said}");
    assert_eq!(result.text, draft.text, "{said}");
}

#[test]
fn spoken_quotes_protect_commands_even_with_a_missing_end_mark() {
    for (said, kept) in [
        ("Quote this: “Plan. Send it.", "Send it"),
        ("Quote this. Send it.", "Send it"),
        ("Запиши дословно. Отправь.", "Отправь"),
        ("Она написала «План. Enter.", "Enter"),
        ("She wrote “Plan. Um, send it.", "send it"),
        ("She asked, “Send it?”", "Send it"),
    ] {
        assert_held(&enabled(), said, kept);
    }
}

#[test]
fn negation_cannot_be_erased_by_cleanup_or_expansion() {
    let path = TextPipeline {
        snippets: vec![snippet("Veto", "Don't.")],
        ..enabled()
    };
    for (said, kept) in [
        ("Draft. Don't. Send it.", "Send it"),
        ("Do not. Um, send it.", "send it"),
        ("Never. Press enter.", "Press enter"),
        ("Пожалуйста, не. Отправь.", "Отправь"),
        ("Draft. Veto. Send it.", "Send it"),
    ] {
        assert_held(&path, said, kept);
    }
}

#[test]
fn saved_phrases_can_claim_part_or_all_of_a_command() {
    let path = TextPipeline {
        replacements: vec![
            DictionaryReplacement::new("1", "draft. Send it", "hold this"),
            DictionaryReplacement::new("2", "akme", "Acme"),
            DictionaryReplacement::new("3", "Семён. Отправь", "Оставь в черновиках"),
        ],
        snippets: vec![
            snippet("Acme. Send it", "Leave in drafts"),
            snippet("We should ship it. Send it", "Wait. Send it."),
            snippet("enter", "the return key"),
        ],
        ..enabled()
    };
    for (said, kept) in [
        ("Unsent-draft. Send it.", "hold this"),
        ("Akme. Send it.", "Leave in drafts"),
        ("Семен. Отправь.", "Оставь в черновиках"),
        ("We should, um, ship it. Send it.", "Wait. Send it."),
        ("Ready. Press enter.", "the return key"),
    ] {
        assert_held(&path, said, kept);
    }
    for said in ["Overdraft. Send it.", "Akme is ready. Send it."] {
        assert_eq!(
            path.process(said).command,
            Some(TrailingCommand::PressReturn),
            "{said}"
        );
    }
}

#[test]
fn a_chain_is_held_without_expanding_the_second_shortcut() {
    let path = TextPipeline {
        snippets: vec![
            snippet("My standard email closing", "Draft"),
            snippet("Draft. Send it", "Leave unsent"),
            snippet("My greeting", "Welcome"),
        ],
        ..enabled()
    };
    let said = "My standard email closing. Send it.";
    assert_held(&path, said, "Draft. Send it.");
    assert_eq!(path.process(said).text, "Draft. Send it.");
    assert_eq!(
        path.process("My greeting. Send it.").command,
        Some(TrailingCommand::PressReturn)
    );
}

#[test]
fn intentional_commands_keep_the_russian_enter_and_case_preferences() {
    let path = TextPipeline {
        replacements: vec![DictionaryReplacement::new("4", "отправь", "ОТПРАВЬ")],
        ..enabled()
    };
    for said in [
        "It’s ready. Send it.",
        "She wrote “Ready”. Press enter.",
        "Проверь тесты. Enter.",
        "План готов. Отправь.",
        "Ready? Send it.",
        "Draft. Um, send it.",
    ] {
        assert_eq!(
            path.process(said).command,
            Some(TrailingCommand::PressReturn),
            "{said}"
        );
    }
    assert_held(&path, "The key is this one. Enter.", "Enter");
}
