//! Tests for `ramble_game::understood`, in English and Russian.

use std::collections::HashSet;
use std::time::{Duration, Instant};

use ramble_game::understood::understood;
use serde_json::Value;

fn load_alike(lang: &str) -> Vec<(String, String)> {
    let json: Value = serde_json::from_str(include_str!("../texts/alike.json")).unwrap();
    json[lang]
        .as_array()
        .unwrap()
        .iter()
        .map(|pair| {
            let arr = pair.as_array().unwrap();
            assert_eq!(arr.len(), 2);
            (
                arr[0].as_str().unwrap().to_owned(),
                arr[1].as_str().unwrap().to_owned(),
            )
        })
        .collect()
}

fn alike_refs(pairs: &[(String, String)]) -> Vec<(&str, &str)> {
    pairs
        .iter()
        .map(|(a, b)| (a.as_str(), b.as_str()))
        .collect()
}

// 1. Empty page has no words to mark.
#[test]
fn empty_text_returns_empty() {
    assert_eq!(understood("", "hello world", &[]), Vec::<bool>::new());
}

// 2. Whitespace-only page has no words to mark.
#[test]
fn whitespace_only_text_returns_empty() {
    assert_eq!(understood("   \t\n ", "hello", &[]), Vec::<bool>::new());
}

// 3. When Ramble writes nothing on an English page, every word stays false.
#[test]
fn nothing_written_en() {
    let page = "Write to the landlord that there is a goose in the lift.";
    assert_eq!(understood(page, "", &[]), vec![false; 12]);
}

// 4. When Ramble writes nothing on a Russian page, every word stays false.
#[test]
fn nothing_written_ru() {
    let page = "Напиши в управляющую компанию, что у нас в лифте гусь.";
    assert_eq!(understood(page, "   ", &[]), vec![false; 10]);
}

// 5. Recognizer output containing only punctuation marks nothing understood.
#[test]
fn punctuation_only_written() {
    assert_eq!(
        understood("hello world", "— ... !!!", &[]),
        vec![false, false]
    );
}

// 6. Repeating the entire English page still marks every word understood.
#[test]
fn everything_written_twice_en() {
    let page = "One last thing. The landlord has just walked in.";
    let twice = format!("{page} {page}");
    assert_eq!(understood(page, &twice, &[]), vec![true; 9]);
}

// 7. Repeating the entire Russian page still marks every word understood.
#[test]
fn everything_written_twice_ru() {
    let page = "Полночь, звонит телефон, а на экране написано: суп.";
    let twice = format!("{page} {page}");
    assert_eq!(understood(page, &twice, &[]), vec![true; 8]);
}

// 8. A stranger's sentences before and after an English page do not hide its words.
#[test]
fn stranger_before_and_after_en() {
    let page = "Steven presses the buttons himself. Ask whether that counts as driving.";
    let written = "Good morning everyone the weather looks fine today \
                   steven presses the buttons himself ask whether that counts as driving \
                   please remember to close the door behind you";
    assert_eq!(understood(page, written, &[]), vec![true; 11]);
}

// 9. A stranger's sentences before and after a Russian page do not hide its words.
#[test]
fn stranger_before_and_after_ru() {
    let page = "Геннадий сам нажимает кнопки. Уточни, нужны ли ему для этого права.";
    let written = "сегодня по радио передавали прогноз погоды на завтра \
                   геннадий сам нажимает кнопки уточни нужны ли ему для этого права \
                   а теперь вернемся к новостям спорта";
    assert_eq!(understood(page, written, &[]), vec![true; 11]);
}

// 10. Reading only the first half of an English page marks that half alone.
#[test]
fn half_a_page_first_half_en() {
    let page = "It stands. It has three doors, which is odd, because we ordered a stool.";
    let written = "it stands it has three doors which";
    assert_eq!(
        understood(page, written, &[]),
        vec![
            true, true, true, true, true, true, true, false, false, false, false, false, false,
            false
        ]
    );
}

// 11. Reading only the second half of a Russian page marks the trailing words alone.
#[test]
fn half_a_page_second_half_ru() {
    let page = "Стоит. Правда, у него три двери, а заказывали мы табуретку.";
    let written = "двери а заказывали мы табуретку";
    assert_eq!(
        understood(page, written, &[]),
        vec![false, false, false, false, false, true, true, true, true, true]
    );
}

// 12. Catching only the middle span of a page marks those exact words.
#[test]
fn half_a_page_middle_en() {
    let page = "Good news, the lift has never been this clean.";
    let written = "the lift has never been";
    assert_eq!(
        understood(page, written, &[]),
        vec![false, false, true, true, true, true, true, false, false]
    );
}

// 13. Swapping two words keeps one word in order, preferring the earlier one.
#[test]
fn words_in_another_order_pair_en() {
    assert_eq!(
        understood("goose lift", "lift goose", &[]),
        vec![true, false]
    );
}

// 14. Reversing three words aligns the middle word in place with two changes instead of four.
#[test]
fn words_in_another_order_triple_en() {
    assert_eq!(
        understood("one two three", "three two one", &[]),
        vec![false, true, false]
    );
}

// 15. Swapping two unequal Russian clauses keeps the longer in-order clause.
#[test]
fn words_in_another_order_blocks_ru() {
    let page = "у нас в лифте гусь";
    let written = "в лифте гусь у нас";
    assert_eq!(
        understood(page, written, &[]),
        vec![false, false, true, true, true]
    );
}

// 16. Swapping two equal-length halves breaks the tie in favour of the earlier half.
#[test]
fn words_in_another_order_equal_halves_en() {
    assert_eq!(
        understood("bread grapes tea milk", "tea milk bread grapes", &[]),
        vec![true, true, false, false]
    );
}

// 17. One page word written as two ("postman" -> "post man") counts as understood.
#[test]
fn one_word_written_as_two_postman() {
    let page = "This morning he let in the postman.";
    let written = "this morning he let in the post man";
    assert_eq!(understood(page, written, &[]), vec![true; 7]);
}

// 18. Two page words written as one ("post man" -> "postman") mark both understood.
#[test]
fn two_words_written_as_one_post_man() {
    let page = "he let in the post man today";
    let written = "he let in the postman today";
    assert_eq!(understood(page, written, &[]), vec![true; 7]);
}

// 19. Hyphenated Russian word written with a space ("всё-таки" -> "все таки") counts.
#[test]
fn one_word_written_as_two_ru_hyphen() {
    let page = "Трубку ему всё-таки дали.";
    let written = "трубку ему все таки дали";
    assert_eq!(understood(page, written, &[]), vec![true; 4]);
}

// 20. Two Russian words written as one ("в слух" -> "вслух") mark both understood.
#[test]
fn two_words_written_as_one_ru() {
    let page = "только не читай его в слух";
    let written = "только не читай его вслух";
    assert_eq!(understood(page, written, &[]), vec![true; 6]);
}

// 21. Straight apostrophe matches text without an apostrophe ("isn't" vs "isnt").
#[test]
fn contraction_straight_and_missing_apostrophe() {
    assert_eq!(
        understood(
            "Add that it isn't aggressive.",
            "add that it isnt aggressive",
            &[]
        ),
        vec![true; 5]
    );
}

// 22. Straight and curly apostrophes match each other in either direction.
#[test]
fn contraction_curly_apostrophe() {
    assert_eq!(
        understood("it isn't aggressive", "it isn\u{2019}t aggressive", &[]),
        vec![true; 3]
    );
    assert_eq!(
        understood("it isn\u{2019}t aggressive", "it isn't aggressive", &[]),
        vec![true; 3]
    );
    assert_eq!(
        understood("it isn\u{2019}t aggressive", "it isnt aggressive", &[]),
        vec![true; 3]
    );
}

// 23. Contraction split at the apostrophe ("isn't" -> "isn t") matches as one-as-two.
#[test]
fn contraction_split_around_apostrophe() {
    assert_eq!(
        understood("it isn't odd", "it isn t odd", &[]),
        vec![true; 3]
    );
}

// 24. "ёж" and "еж" count as the same word regardless of direction or case.
#[test]
fn yo_matches_ye_hedgehog_ru() {
    assert_eq!(understood("ёж", "еж", &[]), vec![true]);
    assert_eq!(understood("еж", "ёж", &[]), vec![true]);
    assert_eq!(understood("ЁЖ", "еж", &[]), vec![true]);
    assert_eq!(understood("Еж", "Ёж", &[]), vec![true]);
}

// 25. Story words with "ё" match plain "е" across a full Russian sentence.
#[test]
fn yo_matches_ye_in_story_ru() {
    let page =
        "Тётя Галя из двенадцатой квартиры назвала его Геннадием, так что теперь всё серьёзно.";
    let written =
        "тетя галя из двенадцатой квартиры назвала его геннадием так что теперь все серьезно";
    assert_eq!(understood(page, written, &[]), vec![true; 13]);
}

// 26. Decomposed Cyrillic "е" with combining diaeresis still folds to "е".
#[test]
fn yo_decomposed_matches_ye_ru() {
    assert_eq!(understood("е\u{0308}ж", "еж", &[]), vec![true]);
}

// 27. Only "ё" folds to "е"; "й" and "и" stay distinct so wrong letters fail.
#[test]
fn short_i_does_not_match_i_ru() {
    assert_eq!(understood("май", "маи", &[]), vec![false]);
}

// 28. A single wrong letter in English must not count as understood.
#[test]
fn one_wrong_letter_does_not_count_en() {
    let page = "there is a goose in the lift";
    let written = "there is a moose in the left";
    assert_eq!(
        understood(page, written, &[]),
        vec![true, true, true, false, true, true, false]
    );
}

// 29. A single wrong letter in Russian must not count as understood.
#[test]
fn one_wrong_letter_does_not_count_ru() {
    let page = "в лифте сидит гусь";
    let written = "в листе сидит гуси";
    assert_eq!(
        understood(page, written, &[]),
        vec![true, false, true, false]
    );
}

// 30. Case and standard English punctuation around words are ignored.
#[test]
fn case_and_punctuation_ignored_en() {
    let page = "Under competition write: my sister Margaret. Under risks write: also Margaret.";
    let written = "under competition write my sister margaret under risks write also margaret";
    assert_eq!(understood(page, written, &[]), vec![true; 11]);
}

// 31. Russian guillemets and colons around words are stripped cleanly.
#[test]
fn case_and_guillemets_ignored_ru() {
    let page = "Не пиши слово «проблема». Напиши: новый сосед, документы пока в работе.";
    let written = "не пиши слово проблема напиши новый сосед документы пока в работе";
    assert_eq!(understood(page, written, &[]), vec![true; 11]);
}

// 32. Hyphenated English words match both joined and space-separated forms.
#[test]
fn hyphenated_english_matches_joined_and_split() {
    let page = "She is eighty-one, and she has a start-up.";
    assert_eq!(
        understood(page, "she is eighty one and she has a startup", &[]),
        vec![true; 8]
    );
    assert_eq!(
        understood(page, "she is eightyone and she has a start up", &[]),
        vec![true; 8]
    );
}

// 33. A standalone em-dash counts as understood when both neighbours are.
#[test]
fn dash_understood_when_both_neighbours_are_en() {
    assert_eq!(
        understood("one — two", "one two", &[]),
        vec![true, true, true]
    );
}

// 34. A standalone em-dash stays false when the neighbour before it was missed.
#[test]
fn dash_not_understood_when_left_neighbour_missed_en() {
    assert_eq!(
        understood("one — two", "two", &[]),
        vec![false, false, true]
    );
}

// 35. A Russian standalone em-dash stays false when the neighbour after it was missed.
#[test]
fn dash_not_understood_when_right_neighbour_missed_ru() {
    assert_eq!(
        understood("гусь — сосед", "гусь", &[]),
        vec![true, false, false]
    );
}

// 36. Leading and trailing dashes lack both neighbours and stay false.
#[test]
fn leading_and_trailing_dashes_stay_false() {
    assert_eq!(
        understood("— гусь — сосед —", "гусь сосед", &[]),
        vec![false, true, true, true, false]
    );
}

// 37. Consecutive punctuation tokens between two understood words both count.
#[test]
fn consecutive_punctuation_parts_follow_word_neighbours() {
    assert_eq!(
        understood("hello — ... world", "hello world", &[]),
        vec![true, true, true, true]
    );
    assert_eq!(
        understood("hello — ... world", "hello", &[]),
        vec![true, false, false, false]
    );
}

// 38. A page with only punctuation tokens returns all false even if written has dashes.
#[test]
fn punctuation_only_page_is_all_false() {
    assert_eq!(understood("— —", "— —", &[]), vec![false, false]);
}

// 39. Standalone dashes in the recognizer text are ignored and do not block matching.
#[test]
fn punctuation_tokens_in_written_are_ignored() {
    assert_eq!(
        understood("good news today", "good — ... news — today", &[]),
        vec![true, true, true]
    );
}

// 40. `alike` matches a pair in both directions regardless of case.
#[test]
fn alike_matches_both_directions_en() {
    let alike = [("steven", "stephen")];
    assert_eq!(
        understood("Steven smiled", "stephen smiled", &alike),
        vec![true, true]
    );
    assert_eq!(
        understood("Stephen smiled", "steven smiled", &alike),
        vec![true, true]
    );
}

// 41. `alike` normalizes punctuation, case, and "ё" inside the pairs themselves.
#[test]
fn alike_case_and_punctuation_normalized() {
    let alike = [("Forty-six", "46"), ("ёлка", "ель")];
    assert_eq!(
        understood("Forty-six screws.", "46 screws", &alike),
        vec![true, true]
    );
    assert_eq!(understood("елка", "ель", &alike), vec![true]);
}

// 42. `alike` pairs are direct, not transitive, so "один" and "одна" stay distinct despite both pairing with "1".
#[test]
fn alike_does_not_chain_transitively_ru() {
    let alike = [("один", "1"), ("одна", "1")];
    assert_eq!(understood("один гусь", "1 гусь", &alike), vec![true, true]);
    assert_eq!(
        understood("одна штука", "1 штука", &alike),
        vec![true, true]
    );
    assert_eq!(
        understood("один гусь", "одна гусь", &alike),
        vec![false, true]
    );
}

// 43. `alike` also works when a word pair merges or splits across a space.
#[test]
fn alike_with_split_and_merge() {
    let alike = [("forty-six", "46")];
    assert_eq!(
        understood("forty six screws", "46 screws", &alike),
        vec![true, true, true]
    );
    assert_eq!(
        understood("46 screws", "forty six screws", &alike),
        vec![true, true]
    );
}

// 44. Empty or punctuation-only pairs in `alike` are ignored without error.
#[test]
fn alike_ignores_empty_and_punctuation_entries() {
    let alike = [("", "goose"), ("—", "lift"), ("cat", "cat")];
    assert_eq!(
        understood("goose lift cat", "goose lift cat", &alike),
        vec![true; 3]
    );
    assert_eq!(understood("goose", "lift", &alike), vec![false]);
}

// 45. `texts/alike.json` obeys the format, 40-pair cap, single-word rule, and story coverage.
#[test]
fn alike_json_matches_rules_and_stories() {
    let en = load_alike("en");
    let ru = load_alike("ru");
    for (lang, pairs, stories_str) in [
        ("en", &en, include_str!("../texts/stories-en.json")),
        ("ru", &ru, include_str!("../texts/stories-ru.json")),
    ] {
        let stories: Value = serde_json::from_str(stories_str).unwrap();
        let mut story_words = HashSet::new();
        for story in stories.as_array().unwrap() {
            for page in story["pages"].as_array().unwrap() {
                for raw in page.as_str().unwrap().split_whitespace() {
                    let clean: String = raw
                        .chars()
                        .flat_map(|c| c.to_lowercase())
                        .filter(|c| c.is_alphanumeric() || *c == '-')
                        .collect();
                    story_words.insert(clean);
                }
            }
        }

        let mut seen = HashSet::new();
        for (a, b) in pairs {
            assert!(!a.is_empty() && !b.is_empty(), "{lang}: empty entry");
            assert!(!b.contains(char::is_whitespace), "{lang}: multi-word {b:?}");
            assert_ne!(a, b, "{lang}: identical pair {a:?}");
            let key = if a < b { (a, b) } else { (b, a) };
            assert!(seen.insert(key), "{lang}: duplicate pair ({a:?}, {b:?})");
            for word in a.split(' ') {
                assert!(
                    story_words.contains(word),
                    "{lang}: {a:?} does not appear in any story page"
                );
            }
            let as_one = [(a.as_str(), b.as_str())];
            assert!(
                understood(a, b, &as_one).iter().all(|is| *is),
                "{lang}: {b:?} isn't taken for {a:?}"
            );
        }
    }
}

// 46. Real English story pages with US spellings and digits pass when paired with `alike.json`.
#[test]
fn real_english_story_pages_with_alike_json() {
    let pairs = load_alike("en");
    let alike = alike_refs(&pairs);

    let cases = [
        (
            "Add that it isn't aggressive. It simply has strong opinions about the fourth floor.",
            "add that it isnt aggressive it simply has strong opinions about the 4th floor",
        ),
        (
            "Don't call it a problem. Call it a new neighbour who hasn't signed anything yet.",
            "dont call it a problem call it a new neighbor who hasnt signed anything yet",
        ),
        (
            "The woman from number twelve has named it Steven, so now it is serious.",
            "the woman from number 12 has named it stephen so now it is serious",
        ),
        (
            "The residents have voted. Nineteen for the goose, two for the stairs, and one for a second goose.",
            "the residents have voted 19 for the goose 2 for the stairs and 1 for a second goose",
        ),
        (
            "Take this down for my grandma. She is eighty-one, and since this morning she has a start-up.",
            "take this down for my grandma she is 81 and since this morning she has a startup",
        ),
        (
            "Write this down: forty-six screws, one key, and a picture of a man who is smiling.",
            "write this down 46 screws 1 key and a picture of a man who is smiling",
        ),
        (
            "Find out whether a fridge may lock itself from the inside, and hurry, the yoghurt is in there.",
            "find out whether a fridge may lock itself from the inside and hurry the yogurt is in there",
        ),
        (
            "Write to the family that dinner is cancelled, because the oven is in a meeting.",
            "write to the family that dinner is canceled because the oven is in a meeting",
        ),
        (
            "The courier rang. He asks whether we have parking for something forty metres high.",
            "the courier rang he asks whether we have parking for something 40 meters high",
        ),
        (
            "How do I return it? The form has three boxes: too big, too small, and wrong colour.",
            "how do i return it the form has 3 boxes too big too small and wrong color",
        ),
        (
            "Mrs Olsen from the bakery sells fish now. She says you have to move with the times.",
            "mrs olsen from the bakery sells fish now she says you have to move with the times",
        ),
    ];

    for (page, written) in cases {
        let res = understood(page, written, &alike);
        assert!(res.iter().all(|&ok| ok), "failed on: {page}");
    }
}

// 47. Real Russian story pages with digits and plain "е" pass when paired with `alike.json`.
#[test]
fn real_russian_story_pages_with_alike_json() {
    let pairs = load_alike("ru");
    let alike = alike_refs(&pairs);

    let cases = [
        (
            "Собрание прошло. Девятнадцать за гуся, двое за лестницу и один за второго гуся.",
            "собрание прошло 19 за гуся двое за лестницу и 1 за второго гуся",
        ),
        (
            "Закажи двести ложек и одного юриста и не перепутай адреса, как в прошлый раз.",
            "закажи 200 ложек и одного юриста и не перепутай адреса как в прошлый раз",
        ),
        (
            "В приложении одна кнопка: «Поешь». Если не нажать, бабушка звонит твоей маме.",
            "в приложении 1 кнопка поешь если не нажать бабушка звонит твоей маме",
        ),
        (
            "С одиннадцати чайник кипит только для тех, кто спросил, как он спал.",
            "с 11 чайник кипит только для тех кто спросил как он спал",
        ),
        (
            "С девяти вечера у нас во дворе корабли, и все, между прочим, очень вежливые.",
            "с 9 вечера у нас во дворе корабли и все между прочим очень вежливые",
        ),
        (
            "Звонил курьер. Спрашивает, есть ли у нас парковка для вещи высотой сорок метров.",
            "звонил курьер спрашивает есть ли у нас парковка для вещи высотой 40 метров",
        ),
    ];

    for (page, written) in cases {
        let res = understood(page, written, &alike);
        assert!(res.iter().all(|&ok| ok), "failed on: {page}");
    }
}

// 48. On equal change counts, an alignment with more understood words beats substitutions.
#[test]
fn tie_prefers_more_understood_over_substitutions() {
    assert_eq!(understood("cat dog", "fox cat", &[]), vec![true, false]);
}

// 49. When a repeated English word appears once in written, the earlier one wins the tie.
#[test]
fn tie_prefers_earlier_repeated_word_en() {
    assert_eq!(
        understood("the cat and the dog", "the dog", &[]),
        vec![true, false, false, false, true]
    );
    assert_eq!(
        understood("go go go", "go go", &[]),
        vec![true, true, false]
    );
}

// 50. When a repeated Russian word appears once in written, the earlier one wins the tie.
#[test]
fn tie_prefers_earlier_repeated_word_ru() {
    assert_eq!(
        understood("гусь и гусь", "гусь", &[]),
        vec![true, false, false]
    );
}

// 51. Even when word 0 cannot match, the frontier keeps the path that understands word 1 earlier.
#[test]
fn tie_prefers_earlier_across_ambiguous_first_step() {
    // sub(a,x) + ins(c) + match(b) + del(c) gives [F, T, F] with 3 changes,
    // beating del(a) + sub(b,x) + match(c) + ins(b) which gives [F, F, T] with 3 changes.
    assert_eq!(
        understood("alpha beta gamma", "noise gamma beta", &[]),
        vec![false, true, false]
    );
}

// 52. Fewer changes line up a repeated word by position rather than stretching from the start.
#[test]
fn substitution_aligns_repeated_word_by_position() {
    // del(a) + sub(b,x) + match(a) costs 2 changes, strictly beating ins(x) + match(a) + 2 del (3).
    assert_eq!(
        understood("the cat the", "a the", &[]),
        vec![false, false, true]
    );
}

// 53. Merging two words into one beats a 1-word match when change counts tie.
#[test]
fn merge_beats_partial_match_on_tie() {
    // ins(post) + merge(post+man, postman) costs 1 change and understands 2 words,
    // beating match(post) + sub(man, postman) which costs 1 change and understands 1 word.
    assert_eq!(
        understood("post man", "post postman", &[]),
        vec![true, true]
    );
}

// 54. Back-to-back 2-to-1 merges and 1-to-2 splits chain cleanly.
#[test]
fn back_to_back_merges_and_splits() {
    assert_eq!(
        understood("post man fire man", "postman fireman", &[]),
        vec![true, true, true, true]
    );
    assert_eq!(
        understood("post man fireman", "postman fire man", &[]),
        vec![true, true, true]
    );
    assert_eq!(
        understood("postman fire man", "post man fireman", &[]),
        vec![true, true, true]
    );
}

// 55. Scattered omissions, insertions, and wrong words in a Russian page mark only exact matches.
#[test]
fn scattered_errors_in_ru_page() {
    let page = "Утром он пропустил курьера, двух школьников и пиццу, а председателя не пропустил.";
    let written = "утром он вдруг пропустил курьера трех школьников и пиццу а не пропустил";
    assert_eq!(
        understood(page, written, &[]),
        vec![true, true, true, true, false, true, true, true, true, false, true, true]
    );
}

// 56. Brute-force search on short sequences proves exact optimality and earliest tie-breaking.
#[test]
fn exhaustive_oracle_matches_dp_on_tricky_small_inputs() {
    struct Oracle<'a> {
        t: &'a [&'a str],
        w: &'a [&'a str],
        alike: &'a [(&'a str, &'a str)],
        cur: Vec<bool>,
        best: Option<(usize, usize, Vec<bool>)>,
    }

    impl Oracle<'_> {
        fn same(&self, a: &str, b: &str) -> bool {
            a == b
                || self
                    .alike
                    .iter()
                    .any(|&(x, y)| (x == a && y == b) || (x == b && y == a))
        }

        fn search(&mut self, i: usize, j: usize, changes: usize) {
            if i == self.t.len() && j == self.w.len() {
                let ok = self.cur.iter().filter(|&&b| b).count();
                let better = match &self.best {
                    None => true,
                    Some((bc, bo, bv)) => {
                        changes < *bc
                            || (changes == *bc && ok > *bo)
                            || (changes == *bc && ok == *bo && self.cur > *bv)
                    }
                };
                if better {
                    self.best = Some((changes, ok, self.cur.clone()));
                }
                return;
            }
            if let Some((bc, _, _)) = self.best {
                if changes > bc {
                    return;
                }
            }

            if i < self.t.len() && j < self.w.len() {
                if self.same(self.t[i], self.w[j]) {
                    self.cur.push(true);
                    self.search(i + 1, j + 1, changes);
                    self.cur.pop();
                } else {
                    self.cur.push(false);
                    self.search(i + 1, j + 1, changes + 1);
                    self.cur.pop();
                }
            }
            if i < self.t.len() && j + 1 < self.w.len() {
                let joined = format!("{}{}", self.w[j], self.w[j + 1]);
                if self.same(self.t[i], &joined) {
                    self.cur.push(true);
                    self.search(i + 1, j + 2, changes);
                    self.cur.pop();
                }
            }
            if i + 1 < self.t.len() && j < self.w.len() {
                let joined = format!("{}{}", self.t[i], self.t[i + 1]);
                if self.same(&joined, self.w[j]) {
                    self.cur.push(true);
                    self.cur.push(true);
                    self.search(i + 2, j + 1, changes);
                    self.cur.pop();
                    self.cur.pop();
                }
            }
            if i < self.t.len() {
                self.cur.push(false);
                self.search(i + 1, j, changes + 1);
                self.cur.pop();
            }
            if j < self.w.len() {
                self.search(i, j + 1, changes + 1);
            }
        }
    }

    let alike = [("ab", "z"), ("c", "k")];
    let cases = [
        ("a b", "b a"),
        ("a b c", "x c b"),
        ("a b a", "x a"),
        ("a b a b", "a b"),
        ("ab b", "a b"),
        ("a b", "a ab"),
        ("a b c", "z k"),
        ("ab c d", "cd a b"),
        ("a b ab", "ab a b"),
        ("a b c d", "d c b a"),
        ("a a a", "aa a"),
        ("a b b a", "b a a"),
        ("z a b", "a b z"),
    ];

    for (text, written) in cases {
        let t: Vec<&str> = text.split_whitespace().collect();
        let w: Vec<&str> = written.split_whitespace().collect();
        let mut oracle = Oracle {
            t: &t,
            w: &w,
            alike: &alike,
            cur: Vec::new(),
            best: None,
        };
        oracle.search(0, 0, 0);
        let expected = oracle.best.unwrap().2;
        assert_eq!(
            understood(text, written, &alike),
            expected,
            "oracle mismatch for text={text:?}, written={written:?}"
        );
    }

    // Also fuzz 150 deterministic short pairs over a small colliding vocabulary.
    let vocab = ["a", "b", "c", "ab", "bc", "z", "k"];
    let mut seed: u64 = 0x5EED_CAFE_1234_5678;
    let mut next_usize = |bound: usize| -> usize {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        ((seed >> 33) as usize) % bound
    };

    for _ in 0..150 {
        let t_len = 1 + next_usize(4);
        let w_len = 1 + next_usize(4);
        let t: Vec<&str> = (0..t_len).map(|_| vocab[next_usize(vocab.len())]).collect();
        let w: Vec<&str> = (0..w_len).map(|_| vocab[next_usize(vocab.len())]).collect();
        let text = t.join(" ");
        let written = w.join(" ");

        let mut oracle = Oracle {
            t: &t,
            w: &w,
            alike: &alike,
            cur: Vec::new(),
            best: None,
        };
        oracle.search(0, 0, 0);
        let expected = oracle.best.unwrap().2;
        assert_eq!(
            understood(&text, &written, &alike),
            expected,
            "fuzzed oracle mismatch for text={text:?}, written={written:?}"
        );
    }
}

// 57. Every page of all twelve stories matches itself completely with matching word counts.
#[test]
fn all_story_pages_match_themselves_en_and_ru() {
    for (lang, stories_str) in [
        ("en", include_str!("../texts/stories-en.json")),
        ("ru", include_str!("../texts/stories-ru.json")),
    ] {
        let pairs = load_alike(lang);
        let alike = alike_refs(&pairs);
        let stories: Value = serde_json::from_str(stories_str).unwrap();
        for story in stories.as_array().unwrap() {
            for page in story["pages"].as_array().unwrap() {
                let page_str = page.as_str().unwrap();
                let count = page_str.split_whitespace().count();
                let res = understood(page_str, page_str, &alike);
                assert_eq!(res, vec![true; count], "{lang}: failed on {page_str:?}");
            }
        }
    }
}

// 58. Non-breaking spaces and repeated whitespace split words cleanly on both sides.
#[test]
fn unicode_spaces_and_repeated_whitespace() {
    let page = "one\u{00A0}two   three\tfour";
    let written = "  one\u{00A0}two\nthree   four  ";
    assert_eq!(understood(page, written, &[]), vec![true; 4]);
}

/// The fastest of five runs. The other tests run beside this one, and on a
/// shared machine one run says how busy the machine was, not how long the work is.
fn fastest<T>(work: impl Fn() -> T) -> (T, Duration) {
    (0..5)
        .map(|_| {
            let start = Instant::now();
            let result = work();
            (result, start.elapsed())
        })
        .min_by_key(|(_, elapsed)| *elapsed)
        .expect("five runs")
}

// 59. Aligning 300 words against 600 stays well below the 20 ms speed bar.
#[test]
fn performance_300_against_600_under_20ms() {
    let text: String = (0..300)
        .map(|i| format!("word{i}"))
        .collect::<Vec<_>>()
        .join(" ");
    let mut written_words = Vec::with_capacity(600);
    for i in 0..150 {
        written_words.push(format!("noise{i}"));
    }
    for i in 0..300 {
        written_words.push(format!("word{i}"));
    }
    for i in 150..300 {
        written_words.push(format!("noise{i}"));
    }
    let written = written_words.join(" ");

    let pairs = load_alike("en");
    let alike = alike_refs(&pairs);

    let (res, elapsed) = fastest(|| understood(&text, &written, &alike));

    eprintln!(
        "300 vs 600 (embedded): {:.2} ms",
        elapsed.as_secs_f64() * 1000.0
    );
    assert_eq!(res, vec![true; 300]);
    assert!(
        elapsed.as_millis() < 20,
        "300 vs 600 took {:.2} ms (limit 20 ms)",
        elapsed.as_secs_f64() * 1000.0
    );

    // Also test a worst-case repetitive input with splits and merges active everywhere.
    let rep_text = "post man postman ".repeat(100);
    let rep_written = "postman post man extra ".repeat(150);
    let (res2, elapsed2) = fastest(|| understood(&rep_text, &rep_written, &alike));

    eprintln!(
        "300 vs 600 (splits/merges + ties): {:.2} ms",
        elapsed2.as_secs_f64() * 1000.0
    );
    assert_eq!(res2.len(), 300);
    assert!(
        elapsed2.as_millis() < 20,
        "repetitive 300 vs 600 took {:.2} ms (limit 20 ms)",
        elapsed2.as_secs_f64() * 1000.0
    );
}

// 60. No pair in `alike.json` lets one wrong letter through. A name is a word like any other.
#[test]
fn one_wrong_letter_does_not_count_with_alike_json() {
    for lang in ["en", "ru"] {
        for (a, b) in load_alike(lang) {
            let is_as_long = a.chars().count() == b.chars().count();
            let wrong = a.chars().zip(b.chars()).filter(|(x, y)| x != y).count();
            assert!(!is_as_long || wrong != 1, "{lang}: {a:?} and {b:?}");
        }
    }

    let pairs = load_alike("en");
    let alike = alike_refs(&pairs);
    assert_eq!(
        understood("Mrs Olsen sells fish", "mrs olson sells fish", &alike),
        vec![true, false, true, true]
    );
}
