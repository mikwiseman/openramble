use ramble_text::{TextPipeline, VoiceSnippet};

#[test]
fn an_alias_needs_russian_in_its_own_sentence() {
    let pipeline = TextPipeline {
        snippets: vec![VoiceSnippet {
            id: "s".into(),
            trigger: "линк".into(),
            expansion: "private".into(),
        }],
        ..TextPipeline::default()
    };
    for sentence in [
        "Привет! Send me the link tomorrow.",
        "Send the link. Спасибо.",
    ] {
        assert_eq!(pipeline.process(sentence).text, sentence);
    }
    assert_eq!(
        pipeline.process("Дай link завтра. Send the link.").text,
        "Дай private завтра. Send the link."
    );
}

#[test]
fn one_russian_word_does_not_turn_english_prose_into_a_shortcut() {
    let mut pipeline = TextPipeline {
        snippets: vec![VoiceSnippet {
            id: "s".into(),
            trigger: "линк".into(),
            expansion: "private".into(),
        }],
        ..TextPipeline::default()
    };
    let sentence = "Send me the link tomorrow.";
    assert_eq!(pipeline.process(sentence).text, sentence);
    assert_eq!(
        pipeline.process("Дай link завтра.").text,
        "Дай private завтра."
    );
    assert_eq!(pipeline.process("Link.").text, "private");
    pipeline.snippets.push(VoiceSnippet {
        id: "t".into(),
        trigger: "link".into(),
        expansion: "public".into(),
    });
    assert_eq!(pipeline.process("Send the link.").text, "Send the public.");
}

#[test]
fn usual_spelling_of_a_snippet() {
    let pipeline = TextPipeline {
        snippets: vec![VoiceSnippet {
            id: "s".into(),
            trigger: "мой имейл".into(),
            expansion: "hi@example.com".into(),
        }],
        ..TextPipeline::default()
    };
    assert_eq!(pipeline.process("Мой email.").text, "hi@example.com");
}

#[test]
fn only_unambiguous_whole_triggers_expand_outside_protected_text() {
    use ramble_text::{snippets, span};
    let snippet = |trigger: &str, expansion: &str| VoiceSnippet {
        id: "s".into(),
        trigger: trigger.into(),
        expansion: expansion.into(),
    };
    let russian = snippet("мой имейл", "address");
    let apply = |text: &str, more: &[VoiceSnippet]| {
        let mut rules = vec![russian.clone()];
        rules.extend_from_slice(more);
        snippets::apply(&rules, text, &span::detect(text))
    };
    assert_eq!(
        apply("Мой email.", &[snippet("мой email", "other")]),
        "other"
    );
    assert_eq!(
        apply("Мой email.", &[snippet("мой емейл", "other")]),
        "Мой email."
    );
    assert_eq!(apply("Дай мой EMAIL завтра.", &[]), "Дай address завтра.");
    for text in ["мой emails", "самой email", "`мой email`", "мой mail"] {
        assert_eq!(apply(text, &[]), text);
    }
    assert_eq!(
        apply("Google Meet!", &[snippet("гугл мит", "room")]),
        "room"
    );
}

#[test]
fn two_spellings_with_the_same_saved_text_agree() {
    let pipeline = TextPipeline {
        snippets: ["мой имейл", "мой емейл"]
            .into_iter()
            .map(|name| VoiceSnippet {
                id: name.into(),
                trigger: name.into(),
                expansion: "me@example.com".into(),
            })
            .collect(),
        ..TextPipeline::default()
    };
    assert_eq!(pipeline.process("Мой email.").text, "me@example.com");
    assert_eq!(
        pipeline.process("Напиши на мой email завтра.").text,
        "Напиши на me@example.com завтра."
    );
}

#[test]
fn product_capitals_in_a_complete_russian_shortcut() {
    use ramble_text::{snippets, span};
    let pipeline = TextPipeline {
        snippets: vec![VoiceSnippet {
            id: "s".into(),
            trigger: "мой гитхаб".into(),
            expansion: "profile".into(),
        }],
        ..TextPipeline::default()
    };
    assert_eq!(pipeline.process("Мой GitHub.").text, "profile");
    for text in [
        "мой GitHub в тексте",
        "`мой GitHub`",
        "мой GitHub.com",
        "мой GitHub/path",
        "мой github/path и github",
        "мой GitHubActions",
    ] {
        assert_eq!(
            snippets::apply(&pipeline.snippets, text, &span::detect(text)),
            text
        );
    }
}
