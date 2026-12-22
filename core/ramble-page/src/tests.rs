use super::*;

fn line(speaker: &str, start: f64, text: &str) -> Line {
    Line {
        speaker: speaker.into(),
        start,
        text: text.into(),
    }
}

fn recording() -> Recording {
    Recording {
        language: "en".into(),
        title: "Weekly call".into(),
        when: "Today · 2 min".into(),
        seconds: 120.0,
        lines: vec![
            line("Anna", 0.4, "Good morning."),
            line("Anna", 6.0, "Shall we start?"),
            line("Mark", 9.7, "Yes."),
            line("Mark", 20.0, ""),
        ],
        loudness: (0..1200).map(|at| (at % 200) as u8).collect(),
        words: Words {
            copy: "Copy text".into(),
            missing: "Not recognized".into(),
            made: "Made with Ramble.".into(),
            ..Words::default()
        },
        ..Recording::default()
    }
}

fn notes_of(notes: &str) -> String {
    let mut page = String::new();
    notes::write(&mut page, notes, &recording());
    page
}

fn between<'a>(text: &'a str, from: &str, to: &str) -> &'a str {
    let start = text.find(from).expect(from) + from.len();
    &text[start..start + text[start..].find(to).expect(to)]
}

#[test]
fn what_was_said_is_there_without_scripts() {
    let page = render(&recording()).with(&[]);
    let said = between(&page, "<section class=\"said\">", "</section>");
    assert_eq!(
        said.matches("<article>").count(),
        2,
        "one turn for each voice"
    );
    for words in ["Good morning.", "Shall we start?", "Yes.", "Not recognized"] {
        assert!(said.contains(words), "{words}");
    }
    assert!(said.contains(
        "<b dir=\"auto\">Mark</b><a class=\"at\" href=\"#line-2\" data-at=\"9.70\">0:09</a>"
    ));
}

#[test]
fn a_recording_without_a_name_is_called_by_its_moment() {
    let mut page = recording();
    page.title = " ".into();
    let shown = render(&page).before;
    assert!(shown.contains("<title>Today · 2 min</title>"));
    assert!(
        shown.contains("<h1 dir=\"auto\">Today · 2 min</h1>\n<div class=\"when\"><span></span>")
    );
    page.when.clear();
    assert!(render(&page).before.contains("<title>Ramble</title>"));
}

#[test]
fn marks_that_cannot_be_seen_do_not_reach_the_page() {
    assert_eq!(escape("a\u{0}\u{7}\u{1b}b\tc\nd"), "ab\tc\nd");
}

#[test]
fn someone_who_goes_on_talking_gets_a_new_time() {
    let mut long = recording();
    long.lines = (0..12)
        .map(|at| line("", f64::from(at) * 30.0, "And then."))
        .collect();
    let page = render(&long).before;
    assert_eq!(page.matches("<article>").count(), 4);
    assert!(!page.contains("<b dir"), "one voice needs no name");
}

#[test]
fn nothing_that_was_said_becomes_part_of_the_page() {
    let mut sly = recording();
    let code = "</script><script>alert(1)</script><img src=x onerror=\"alert(2)\">";
    sly.title = code.into();
    sly.when = code.into();
    sly.lines = vec![line(code, 0.0, code)];
    sly.notes = Some(format!("{code}\n- [ ] {code}\n# {code}\n**{code}**"));
    sly.words.unfinished = Some(code.into());
    let page = render(&sly).before;
    assert!(!page.contains("<img") && !page.contains("<script>alert"));
    assert!(page.contains("&lt;/script&gt;&lt;script&gt;alert(1)"));
}

#[test]
fn the_page_asks_no_server_for_anything() {
    let mut full = recording();
    full.sound = Some("audio/mp4".into());
    let page = render(&full).with(b"sound");
    for reach in [
        "http:", "https:", "url(\"", "@import", "import(", "fetch(", "<link",
    ] {
        assert!(!page.contains(reach), "{reach}");
    }
    // The one thing with an address is the sound, and that is in the page.
    assert_eq!(page.replace("src=\"data:", "").matches("src=").count(), 0);
    let policy = between(&page, "Content-Security-Policy\" content=\"", "\">");
    assert!(policy.starts_with("default-src 'none'; "));
    // The policy allows exactly the two blocks that are there.
    let style = between(&page, "<style>", "</style>");
    let script = between(&page, "<script type=\"module\">", "</script>");
    assert!(policy.contains(&format!("style-src {};", hash(style))));
    assert!(policy.contains(&format!("script-src {};", hash(script))));
    assert!(!script.lines().any(|line| line.starts_with("import ")));
    // A browser hashes the blocks with line feeds only, wherever it was built.
    assert!(!style.contains('\r') && !script.contains('\r'));
    assert_eq!(unix("one\r\ntwo\rthree\n"), "one\ntwo\nthree\n");
}

#[test]
fn the_sound_lies_in_the_page() {
    let mut full = recording();
    assert!(!render(&full).with(&[]).contains("class=\"play\""));
    full.sound = Some("audio/mp4".into());
    let page = render(&full);
    // A plain player, which works where a page may not run scripts.
    assert!(page.with(b"sound").contains(
        "<audio id=\"sound\" controls preload=\"none\" src=\"data:audio/mp4;base64,c291bmQ=\"></audio>"
    ));
    assert!(page.before.contains("class=\"play\""));
    assert!(page.before.contains("media-src data: blob:;"));
}

#[test]
fn the_field_has_a_reed_for_every_slice() {
    let page = render(&recording()).before;
    let list = between(&page, "data-loudness=\"", "\"");
    assert_eq!(list.split(',').count(), REEDS_IN_FIELD);
    assert_eq!(slices(&[0, 0, 255]), [0, 0, 1000]);
    assert_eq!(slices(&[]), Vec::<u32>::new());
    assert_eq!(slices(&[0, 100, 4, 50]), [0, 1000, 2, 250]);
    // A soft voice is drawn, alone and beside a loud one.
    assert_eq!(slices(&[0, 2, 4]), [0, 250, 1000]);
    assert_eq!(slices(&[2, 255]), [1, 1000]);

    let mut silent = recording();
    silent.loudness = vec![0; 1200];
    assert!(!render(&silent).before.contains("class=\"field\""));
}

#[test]
fn the_loudness_comes_from_the_peaks() {
    let mut peaks = b"ORPK\x01\x00\x02\x00\x40\x06\x00\x00\x03\x00\x00\x00".to_vec();
    peaks.extend([10, 3, 0, 250, 7, 7, 9]);
    assert_eq!(loudness(&peaks), [10, 250, 7]);
    for other in [&b"RIFF\x01\x00\x02\x00"[..], b"ORPK", b""] {
        assert_eq!(loudness(other), Vec::<u8>::new());
    }
}

#[test]
fn a_file_name_fits_every_system() {
    assert_eq!(file_name("Weekly call: 14:00"), "Weekly call. 14.00.html");
    assert_eq!(file_name("a/b\\c|d*e?\"f\"<g>\n"), "a-b-c-d e f g.html");
    assert_eq!(file_name("Планёрка…"), "Планёрка….html");
    assert_eq!(file_name(" .. "), "Ramble.html");
    assert_eq!(file_name(&"я".repeat(300)).chars().count(), 85);
    assert!(file_name(&"🌾".repeat(300)).len() <= 245, "bytes count");
    // "Call exe.html" must not read as "Call lmth.exe".
    assert_eq!(file_name("Call \u{202e}exe"), "Call exe.html");
}

#[test]
fn notes_are_drawn_as_notes() {
    assert_eq!(
        notes_of("It goes out\non **Friday**.\n\n## To do\n- [ ] Tell the shop\n- [x] Pictures\n- Milk\n\n1. First\n2. Second"),
        "<p>It goes out on <b>Friday</b>.</p>\n<h2>To do</h2>\n<ul>\n\
         <li class=\"to-do\">Tell the shop</li>\n<li class=\"to-do done\">Pictures</li>\n<li>Milk</li>\n</ul>\n\
         <ol>\n<li>First</li>\n<li>Second</li>\n</ol>\n"
    );
    for plain in [
        "2 * 3 = 6",
        "a [note]",
        "#hashtag",
        "**",
        "3.5 metres",
        "50 % [",
        "é*è",
    ] {
        assert_eq!(notes_of(plain), format!("<p>{plain}</p>\n"));
    }
}

#[test]
fn a_time_in_the_notes_leads_to_what_was_said_then() {
    assert_eq!(
        notes_of("Agreed [0:09]"),
        "<p>Agreed <a class=\"at\" href=\"#line-2\" data-at=\"9.00\">0:09</a></p>\n"
    );
    assert!(notes_of("[0:08]").contains("#line-1"));
    // Not a time, or one that the recording never reached.
    for plain in ["[2:01]", "[0:9]", "[10:75]", "[1:2:3:4]", "[]"] {
        assert_eq!(notes_of(plain), format!("<p>{plain}</p>\n"));
    }
}

#[test]
fn hebrew_runs_from_the_right() {
    let mut page = recording();
    page.language = "he".into();
    assert!(render(&page)
        .before
        .contains("<html lang=\"he\" dir=\"rtl\">"));
}

#[test]
fn a_page_can_be_asked_for_in_json() {
    let page: Recording = serde_json::from_str(
        r#"{"title":"Call","seconds":3,"lines":[{"start":1.5,"text":"Hello"}],"words":{"copy":"Copy"}}"#,
    )
    .expect("reads");
    assert!(render(&page).before.contains(">Hello</p>"));
}

/// The page cannot read the apps' generated colours, so it is held to them.
#[test]
fn the_colours_are_the_ones_of_the_apps() {
    let tokens = include_str!("../../../apps/desktop/ui/tokens.css");
    let (light, dark) = tokens.split_once(":root.dark {").expect("a dark side");
    let (own_light, own_dark) = STYLE
        .split_once("@media screen and (prefers-color-scheme: dark)")
        .expect("a dark side");
    for (own, theirs) in [(own_light, light), (between(own_dark, "{", "}"), dark)] {
        let mut known = 0;
        for colour in own.split(';').filter_map(|it| {
            it.trim()
                .rsplit_once('\n')
                .map_or(Some(it.trim()), |(_, last)| Some(last.trim()))
        }) {
            if colour.starts_with("--") && colour.contains(": #") {
                assert!(theirs.contains(&format!("  {colour};")), "{colour}");
                known += 1;
            }
        }
        assert!(known >= 6, "{known}");
    }
}
