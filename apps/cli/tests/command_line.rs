//! What the tool says before it needs a model: its help, a person's mistakes,
//! and files it cannot read or must not write over.

use std::path::Path;
use std::process::{Command, Output};

fn openramble(folder: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_openramble"))
        .args(args)
        .env("OPENRAMBLE_MODEL_DIR", folder)
        .current_dir(folder)
        .output()
        .unwrap()
}

/// A folder whose "model" would fail to load, so a test that passes proves
/// that the tool did not get that far.
fn folder() -> tempfile::TempDir {
    let folder = tempfile::tempdir().unwrap();
    std::fs::write(folder.path().join("model.gguf"), b"not a model").unwrap();
    std::fs::write(folder.path().join("a.wav"), b"not a sound").unwrap();
    std::fs::write(folder.path().join("a.mp3"), b"not a sound").unwrap();
    folder
}

fn said(output: &Output) -> String {
    String::from_utf8(output.stderr.clone()).unwrap()
}

#[test]
fn help_has_every_option_in_its_column() {
    let folder = folder();
    let help = openramble(folder.path(), &["--help"]);
    assert!(help.status.success());
    let help = String::from_utf8(help.stdout).unwrap();
    let source = include_str!("../src/main.rs");
    let options = source
        .lines()
        .filter_map(|line| line.trim().strip_prefix("\"--")?.split_once('"'))
        .map(|(name, _)| format!("--{name}"))
        .filter(|name| name != "--");
    let mut count = 0;
    for option in options {
        assert!(help.contains(&option), "{option}");
        count += 1;
    }
    assert!(count >= 14, "{count}");
    assert!(help.contains("\n  --format text|json|srt  what to write"));
    assert!(help.lines().all(|line| line.chars().count() <= 90));
}

#[test]
fn a_mistake_gets_one_plain_sentence() {
    let folder = folder();
    for (args, words) in [
        (&["--format", "xml", "a.wav"][..], "text, json or srt"),
        (&["--workers", "0", "a.wav"], "at least 1"),
        (&["--max-chunk", "500", "a.wav"], "5 to 120 seconds"),
        (&["--colour", "a.wav"], "there is no option --colour"),
        (&["--workers"], "--workers needs a value"),
        (&[], "which file?"),
        (&["a.wav", "a.mp3"], "several files need --output-dir"),
        (&["serve"], "serve needs --keys"),
        (&["missing.wav"], "missing.wav: there is no such file"),
        (&["."], ".: it is a folder"),
        (
            &["--model-dir", "nowhere", "a.wav"],
            "there is no .gguf model in nowhere",
        ),
        (&["--segments", "a.wav", "a.wav"], "a.wav: not a JSON list"),
        (
            &["--vocabulary", "nowhere", "a.wav"],
            "nowhere: there is no such file",
        ),
    ] {
        let output = openramble(folder.path(), args);
        let said = said(&output);
        assert_eq!(output.status.code(), Some(1), "{args:?}");
        assert!(said.contains(words), "{args:?}: {said}");
        assert!(
            !said.contains("os error") && said.lines().count() <= 2,
            "{said}"
        );
        assert!(output.stdout.is_empty());
    }
}

#[test]
fn a_part_that_makes_no_sense_is_named() {
    let folder = folder();
    let list = folder.path().join("parts.json");
    for (parts, words) in [
        (
            r#"[{"start": 0, "end": 2}, {"start": 3, "end": 1}]"#,
            "part 2: it ends before it starts",
        ),
        (r#"[{"end": 2}]"#, "part 1: \"start\" must be in seconds"),
        (
            r#"[{"start": -1, "end": 2}]"#,
            "part 1: \"start\" must be in seconds",
        ),
    ] {
        std::fs::write(&list, parts).unwrap();
        let output = openramble(folder.path(), &["--segments", "parts.json", "a.wav"]);
        assert!(said(&output).contains(words), "{}", said(&output));
    }
}

/// Found out before the work, not after it.
#[test]
fn a_transcript_that_is_there_is_left_as_it_is() {
    let folder = folder();
    let out = folder.path().join("out");
    std::fs::create_dir(&out).unwrap();
    for name in ["a.txt", "a-2.txt"] {
        std::fs::write(out.join(name), "mine").unwrap();
    }
    let output = openramble(folder.path(), &["--output-dir", "out", "a.wav", "a.mp3"]);
    assert_eq!(output.status.code(), Some(1));
    let said = said(&output);
    assert!(said.contains("a.wav: out/a.txt is there already"), "{said}");
    assert!(
        said.contains("a.mp3: out/a-2.txt is there already"),
        "{said}"
    );
    assert!(said.contains("2 of 2 files failed"), "{said}");
    assert_eq!(std::fs::read_to_string(out.join("a.txt")).unwrap(), "mine");
}

/// A system lets a program hold only so many files at once, and a folder can
/// have more.
#[test]
fn more_files_than_may_be_open_at_once_are_all_taken() {
    let folder = folder();
    let names: Vec<String> = (0..200).map(|at| format!("{at}.wav")).collect();
    for name in &names {
        std::fs::write(folder.path().join(name), b"not a sound").unwrap();
    }
    let output = Command::new("sh")
        .args([
            "-c",
            "ulimit -n 64 && exec \"$0\" --output-dir words \"$@\"",
        ])
        .arg(env!("CARGO_BIN_EXE_openramble"))
        .args(&names)
        .env("OPENRAMBLE_MODEL_DIR", folder.path())
        .current_dir(folder.path())
        .output()
        .unwrap();
    let said = said(&output);
    assert!(!said.contains(".wav"), "{said}");
    assert!(said.contains("could not start"), "{said}");
}

#[test]
fn a_server_that_cannot_listen_says_why() {
    let folder = folder();
    std::fs::write(
        folder.path().join("keys"),
        format!("anna {}\n", "ab".repeat(32)),
    )
    .unwrap();
    let held = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let taken = held.local_addr().unwrap().to_string();
    for (address, why) in [
        (taken.as_str(), "another program already listens there"),
        ("nonsense", "an address looks like 127.0.0.1:8080"),
    ] {
        let output = openramble(
            folder.path(),
            &["serve", "--keys", "keys", "--listen", address],
        );
        assert_eq!(output.status.code(), Some(1));
        let said = said(&output);
        assert!(
            said.contains(&format!("cannot listen on {address}: {why}")),
            "{said}"
        );
    }
}
