use ramble_text::{dictionary::DictionaryReplacement, TextPipeline, TrailingCommand, VoiceSnippet};

fn pipeline() -> TextPipeline {
    TextPipeline {
        replacements: vec![
            DictionaryReplacement::new("1", "draft. Send it", "hold this"),
            DictionaryReplacement::new("2", "akme", "Acme"),
        ],
        snippets: vec![VoiceSnippet {
            id: "3".into(),
            trigger: "Acme. Send it".into(),
            expansion: "Leave in drafts".into(),
        }],
        allow_press_return_command: true,
        ..TextPipeline::default()
    }
}

fn assert_draft(said: &str, kept: &str) {
    assert_draft_in(pipeline(), said, kept);
}

fn assert_draft_in(mut path: TextPipeline, said: &str, kept: &str) {
    path.allow_press_return_command = false;
    let draft = path.process(said).text;
    assert!(
        draft.to_lowercase().contains(&kept.to_lowercase()),
        "{said}"
    );
    path.allow_press_return_command = true;
    let result = path.process(said);
    assert_eq!(result.command, None, "{said}");
    assert_eq!(result.text, draft, "{said}");
}

#[test]
fn saved_ending_after_a_hyphen_uses_the_dictionary_boundary() {
    assert_draft("Unsent-draft. Send it.", "hold this");
}

#[test]
fn saved_ending_can_be_a_snippet_after_dictionary_spelling() {
    assert_draft("Akme. Send it.", "Leave in drafts");
}

#[test]
fn a_second_dictionary_rule_can_claim_the_command() {
    let path = TextPipeline {
        replacements: vec![
            DictionaryReplacement::new("1", "personal computer", "PC"),
            DictionaryReplacement::new("2", "PC. Send it", "Keep this private"),
        ],
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    assert_eq!(
        path.process("Personal computer is ready. Send it.").command,
        Some(TrailingCommand::PressReturn)
    );
    assert_draft_in(path, "Personal computer. Send it.", "Keep this private");
}

#[test]
fn typography_can_complete_a_bilingual_snippet() {
    let path = TextPipeline {
        snippets: vec![VoiceSnippet {
            id: "1".into(),
            trigger: "It's ready. Отправь".into(),
            expansion: "Keep this private".into(),
        }],
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    assert_draft_in(path, "It’s ready. Отправь.", "Keep this private");
}

#[test]
fn a_quoted_snippet_can_expand_to_another_command() {
    let path = TextPipeline {
        snippets: vec![VoiceSnippet {
            id: "1".into(),
            trigger: "He wrote \"ready\". Send it".into(),
            expansion: "Keep this private. Send it.".into(),
        }],
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    assert_draft_in(
        path,
        "He wrote “ready”. Send it.",
        "Keep this private. Send it.",
    );
}

#[test]
fn an_unrelated_spelling_or_a_suffix_inside_a_word_still_allows_return() {
    for said in ["Overdraft. Send it.", "Akme is ready. Send it."] {
        assert_eq!(
            pipeline().process(said).command,
            Some(TrailingCommand::PressReturn),
            "{said}"
        );
    }
}

#[test]
fn cleanup_can_complete_a_saved_phrase_that_ends_in_a_command() {
    let make = || TextPipeline {
        snippets: [
            ("My standard email closing", "Draft"),
            ("Draft. Send it", "Leave unsent"),
            ("My second email closing", "On hold"),
            ("On hold. Send it", "Wait. Send it."),
            ("We should ship it. Send it", "Leave in drafts"),
            ("Я не уверен. Отправь", "Оставь в черновиках"),
            ("She agreed. Send it", "Do not send. Send it."),
        ]
        .iter()
        .map(|(a, b)| VoiceSnippet {
            id: a.to_string(),
            trigger: a.to_string(),
            expansion: b.to_string(),
        })
        .collect(),
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    for (said, kept) in [
        // Only spoken words start a shortcut, so what one expands to starts no
        // other. The ending now reads like a saved phrase and stays a draft.
        ("My standard email closing. Send it.", "Draft. Send it"),
        ("My second email closing. Send it.", "On hold. Send it"),
        ("We should, um, ship it. Send it.", "Leave in drafts"),
        ("Я, э, не уверен. Отправь.", "Оставь в черновиках"),
        ("She, um, agreed. Send it.", "Do not send. Send it."),
    ] {
        assert_draft_in(make(), said, kept);
    }
    assert_eq!(
        make()
            .process("We should, um, ship it tomorrow. Send it.")
            .command,
        Some(TrailingCommand::PressReturn)
    );
}

#[test]
fn a_saved_phrase_keeps_its_own_to_night() {
    let path = TextPipeline {
        snippets: vec![VoiceSnippet {
            id: "1".into(),
            trigger: "Set the display to night. Send it".into(),
            expansion: "Leave in drafts".into(),
        }],
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    assert_draft_in(
        path.clone(),
        "Set the display to night. Send it.",
        "Leave in drafts",
    );
    let other = path.process("Help the team to night. Send it.");
    assert_eq!(other.command, Some(TrailingCommand::PressReturn));
    assert_eq!(other.text, "Help the team tonight.");

    let entry = TextPipeline {
        replacements: vec![DictionaryReplacement::new(
            "1",
            "the to-night. Send it",
            "hold this",
        )],
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    assert_eq!(entry.process("Show the to-night. Send it.").command, None);
}

/// Only the phrase itself keeps its two words, whatever else is said around it.
#[test]
fn a_saved_split_day_leaves_the_others_to_be_joined() {
    let path = |saved: &[(&str, &str)]| TextPipeline {
        snippets: saved
            .iter()
            .map(|(trigger, expansion)| VoiceSnippet {
                id: trigger.to_string(),
                trigger: trigger.to_string(),
                expansion: expansion.to_string(),
            })
            .collect(),
        allow_press_return_command: true,
        ..TextPipeline::default()
    };
    assert_draft_in(
        path(&[("That is to day's plan. Send it", "Leave in drafts")]),
        "That is to day's plan. Send it.",
        "Leave in drafts",
    );
    let two = path(&[
        ("I work to day", "On site"),
        ("Help the team tonight. Send it", "Leave in drafts"),
    ]);
    let own = two.process("I work to day. Help the team to night. Send it.");
    assert_eq!(own.command, None);
    assert_eq!(own.text, "On site. Leave in drafts.");
    let other = two.process("I work to day. Call the team to night. Send it.");
    assert_eq!(other.command, Some(TrailingCommand::PressReturn));
    assert_eq!(other.text, "On site. Call the team tonight.");
}
