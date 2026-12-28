//! Tests for the Two Languages round: bilingual gating, switch offset accuracy,
//! state machine transitions, language-change metadata marks, and text decks.

use ramble_game::mark::{detect_script_switches, switch_at_word, Delivery, RoundKind};
use ramble_game::two_languages::{
    available_language_pair, two_language_sets, TwoEffect, TwoEvent, TwoLanguagesGame, TwoScene,
};
use ramble_game::{TWO_EN_RU, TWO_RU_EN};

#[test]
fn two_languages_round_is_offered_only_for_two_supported_dictation_languages() {
    // Monolingual users never see the Two Languages round.
    assert_eq!(available_language_pair(&[]), None);
    assert_eq!(available_language_pair(&["en"]), None);
    assert_eq!(available_language_pair(&["en-US", "en-GB"]), None);
    assert_eq!(available_language_pair(&["ru-RU"]), None);
    // Unsupported pairs stay hidden until a deck exists for them.
    assert_eq!(available_language_pair(&["en-US", "de-DE"]), None);
    assert_eq!(available_language_pair(&["fr", "es"]), None);
    // Bilingual English + Russian users get the pair in their preference order!
    assert_eq!(
        available_language_pair(&["en-US", "ru-RU"]),
        Some(("en", "ru"))
    );
    assert_eq!(
        available_language_pair(&["ru_RU", "en_GB"]),
        Some(("ru", "en"))
    );
    assert_eq!(
        available_language_pair(&["de-DE", "ru-RU", "en-US"]),
        Some(("ru", "en"))
    );
}

#[test]
fn every_bilingual_page_has_exact_switch_offsets_and_full_alphabet_spread() {
    let en_alpha = "abcdefghijklmnopqrstuvwxyz";
    let ru_alpha = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя";

    for (from, to, raw) in [("en", "ru", TWO_EN_RU), ("ru", "en", TWO_RU_EN)] {
        assert!(!raw.is_empty());
        let sets = two_language_sets(from, to);
        assert_eq!(sets.len(), 2, "{from}->{to}: expected 2 sets of 6");
        let pages: Vec<_> = sets.iter().flat_map(|s| s.pages.iter()).collect();
        assert_eq!(pages.len(), 12, "{from}->{to}: expected 12 pages");

        let mut combined = String::new();
        for page in &pages {
            assert!(!page.text.contains('!'), "{}: exclamation mark", page.id);
            assert_eq!(page.from, from);
            assert_eq!(page.to, to);
            assert_eq!(page.switches.len(), 1, "{}: expected 1 switch", page.id);
            let sw = &page.switches[0];
            assert_eq!(sw.from, from);
            assert_eq!(sw.to, to);
            // Byte offset points at the exact start of the switched word in UTF-8.
            let tail = &page.text[sw.byte_offset..];
            let words: Vec<&str> = page.text.split_whitespace().collect();
            assert!(tail.starts_with(words[sw.word_index]), "{}", page.id);
            // Independent script-transition detector agrees on every single page!
            let detected = detect_script_switches(&page.text, from, to);
            assert_eq!(
                detected, page.switches,
                "{}: script switch mismatch",
                page.id
            );
            // Character offset matches byte offset prefix char count.
            assert_eq!(page.text[..sw.byte_offset].chars().count(), sw.char_offset);
            combined.push_str(&page.text.to_lowercase());
            combined.push(' ');
        }

        for ch in en_alpha.chars() {
            assert!(
                combined.contains(ch),
                "{from}->{to}: missing EN letter {ch}"
            );
        }
        for ch in ru_alpha.chars() {
            assert!(
                combined.contains(ch),
                "{from}->{to}: missing RU letter {ch}"
            );
        }
    }

    assert!(two_language_sets("en", "de").is_empty());
}

#[test]
fn switch_at_word_computes_exact_utf8_byte_and_char_offsets() {
    let text = "Передай, пожалуйста, что я уже в пути, just stuck behind a tram.";
    let sw = switch_at_word(text, 7, "ru", "en").expect("switch at word 7");
    assert_eq!(sw.word_index, 7);
    assert_eq!(&text[sw.byte_offset..sw.byte_offset + 4], "just");
    assert_eq!(text[..sw.byte_offset].chars().count(), sw.char_offset);
    assert!(
        sw.byte_offset > sw.char_offset,
        "Cyrillic prefix is multi-byte UTF-8"
    );
}

#[test]
fn two_languages_round_marks_every_kept_take_with_language_change_places() {
    let set = two_language_sets("en", "ru").into_iter().next().unwrap();
    let pages = set.pages;
    assert_eq!(pages.len(), 6);

    let alike = vec![
        ("eleven".to_string(), "11".to_string()),
        ("пять".to_string(), "5".to_string()),
    ];
    let mut game = TwoLanguagesGame::new(pages.clone(), alike);

    // Room silence calibration
    assert_eq!(game.view().scene, TwoScene::Room);
    for _ in 0..50 {
        let _ = game.step(TwoEvent::Frame {
            level: -64.0,
            clipped: 0.0,
        });
        if game.view().scene != TwoScene::Room {
            break;
        }
    }
    assert_eq!(game.view().scene, TwoScene::Page);

    let mut kept_marks = Vec::new();
    for (idx, page_text) in pages.iter().enumerate() {
        assert_eq!(game.view().scene, TwoScene::Page);
        assert_eq!(game.view().page, idx);

        // Speak the page, then pause to complete.
        let mut kept_now = false;
        for f in 0..220 {
            let level = if f < 75 { -22.0 } else { -64.0 };
            for eff in game.step(TwoEvent::Frame {
                level,
                clipped: 0.0,
            }) {
                if let TwoEffect::Keep { page, mark } = eff {
                    assert_eq!(page, idx);
                    kept_marks.push(mark);
                    kept_now = true;
                }
            }
            if kept_now {
                break;
            }
        }
        assert!(kept_now, "page {idx} did not finish");

        // Simulate recognizer getting all words on pages 0..4, and only the first half on page 5.
        let written = if idx < 5 {
            Some(page_text.text.clone())
        } else {
            let sw = page_text.switches[0].byte_offset;
            Some(page_text.text[..sw].to_string())
        };
        let _ = game.step(TwoEvent::Written {
            page: idx,
            words: written,
        });

        for _ in 0..40 {
            let _ = game.step(TwoEvent::Frame {
                level: -64.0,
                clipped: 0.0,
            });
            if matches!(game.view().scene, TwoScene::Page | TwoScene::Over) {
                break;
            }
        }
    }

    assert_eq!(game.view().scene, TwoScene::Over);
    assert_eq!(kept_marks.len(), 6);

    for (idx, mark) in kept_marks.iter().enumerate() {
        assert_eq!(mark.round, RoundKind::TwoLanguages);
        assert_eq!(mark.delivery, Delivery::Spoken);
        assert_eq!(mark.page_id, pages[idx].id);
        assert_eq!(mark.languages, vec!["en", "ru"]);
        assert_eq!(mark.switches, pages[idx].switches);
        let sw = &pages[idx].switches[0];
        assert!(mark
            .file_stem()
            .ends_with(&format!(".en-ru.w{}", sw.word_index)));
        let json = mark.to_json();
        assert!(json.contains("\"round\":\"two-languages\""));
        assert!(json.contains(&format!("\"word_index\":{}", sw.word_index)));
        assert!(json.contains(&format!("\"byte_offset\":{}", sw.byte_offset)));
    }

    let outcome = game.outcome();
    assert_eq!(outcome.pages_done, 6);
    assert_eq!(outcome.total_pages, 6);
    assert_eq!(outcome.switches_followed, 5);
    assert_eq!(outcome.unwritten, 0);
    assert!(outcome.first_understood == outcome.first_words);
    assert!(outcome.second_understood < outcome.second_words);
}

#[test]
fn two_languages_halt_resume_and_again_drop_open_page_without_losing_previous() {
    let pages = two_language_sets("ru", "en")
        .into_iter()
        .next()
        .unwrap()
        .pages;
    let mut game = TwoLanguagesGame::new(pages, Vec::new());

    for _ in 0..50 {
        let _ = game.step(TwoEvent::Frame {
            level: -64.0,
            clipped: 0.0,
        });
        if game.view().scene == TwoScene::Page {
            break;
        }
    }

    // Complete page 0 with Next after speaking enough of the page.
    for _ in 0..80 {
        let _ = game.step(TwoEvent::Frame {
            level: -22.0,
            clipped: 0.0,
        });
    }
    let _ = game.step(TwoEvent::Next);
    for _ in 0..40 {
        let _ = game.step(TwoEvent::Frame {
            level: -64.0,
            clipped: 0.0,
        });
        if game.view().scene == TwoScene::Page {
            break;
        }
    }
    assert_eq!(game.view().page, 1);

    // Halt while reading page 1 drops page 1 and preserves page 0.
    let effects = game.step(TwoEvent::Halt);
    assert!(effects
        .iter()
        .any(|e| matches!(e, TwoEffect::Drop { page: 1 })));
    assert_eq!(game.view().scene, TwoScene::Paused);
    assert_eq!(game.view().lines.len(), 1);

    // Resume restarts page 1 from the top.
    let effects = game.step(TwoEvent::Resume);
    assert!(effects
        .iter()
        .any(|e| matches!(e, TwoEffect::Begin { page: 1, .. })));
    assert_eq!(game.view().scene, TwoScene::Page);
    assert_eq!(game.view().page, 1);

    // Again drops and reopens page 1.
    let effects = game.step(TwoEvent::Again);
    assert!(effects
        .iter()
        .any(|e| matches!(e, TwoEffect::Drop { page: 1 })));
    for _ in 0..6 {
        let _ = game.step(TwoEvent::Frame {
            level: -64.0,
            clipped: 0.0,
        });
    }
    assert_eq!(game.view().scene, TwoScene::Page);
    assert_eq!(game.view().page, 1);
}

#[test]
fn next_cannot_keep_a_silent_bilingual_page_even_on_retry() {
    let set = two_language_sets("en", "ru").remove(0);
    let mut game = TwoLanguagesGame::new(set.pages, Vec::new());
    let frame = |level| TwoEvent::Frame {
        level,
        clipped: 0.0,
    };
    for _ in 0..42 {
        game.step(frame(-64.0));
    }
    for level in [-120.0, -64.0, -120.0] {
        for _ in 0..20 {
            game.step(frame(level));
        }
        let effects = game.step(TwoEvent::Next);
        assert_eq!(effects, [TwoEffect::Drop { page: 0 }]);
        assert!(game.view().lines.is_empty());
        assert!(game.view().hint.is_some());
        for _ in 0..3 {
            game.step(frame(-64.0));
        }
    }
    for _ in 0..100 {
        game.step(frame(-22.0));
    }
    assert!(matches!(
        game.step(TwoEvent::Next).as_slice(),
        [TwoEffect::Keep { page: 0, .. }]
    ));
}

#[test]
fn a_muted_room_cannot_turn_the_noise_floor_into_a_bilingual_reading() {
    let set = two_language_sets("en", "ru").remove(0);
    let mut game = TwoLanguagesGame::new(set.pages, Vec::new());
    let frame = |level| TwoEvent::Frame {
        level,
        clipped: 0.0,
    };
    for _ in 0..42 {
        game.step(frame(-120.0));
    }
    // A short attempt, then a long one. Both clear the room by > 9 dB.
    for (level, frames) in [(-100.0, 4), (-66.0, 120)] {
        for _ in 0..frames {
            game.step(frame(level));
        }
        assert_eq!(game.step(TwoEvent::Next), [TwoEffect::Drop { page: 0 }]);
        assert!(game.view().lines.is_empty());
        for _ in 0..3 {
            game.step(frame(-120.0));
        }
    }
    // Soft speech above the classifier floor is still a reading.
    for _ in 0..120 {
        game.step(frame(-56.0));
    }
    assert!(matches!(
        game.step(TwoEvent::Next).as_slice(),
        [TwoEffect::Keep { page: 0, .. }]
    ));
}
