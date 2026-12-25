//! Holds the port to what the game in the browser answers.
//! `rules-recorded.json` is a recording: never edit it to make a test pass.

use ramble_game::loud::{mean, measure, percentile};
use ramble_game::rules::{
    are_gone, comer, expected, guests_at, result, shares, tune, Guest, Reader, Verdict,
};
use serde_json::Value;

const EPS: f64 = 1e-9;

fn recorded() -> Value {
    serde_json::from_str(include_str!("rules-recorded.json")).unwrap()
}

fn guest_from_name(name: &str) -> Guest {
    Guest::ALL
        .into_iter()
        .find(|guest| guest.name() == name)
        .unwrap_or_else(|| panic!("unknown guest: {name}"))
}

fn verdict_from_value(value: &Value) -> Option<Verdict> {
    match value.as_str() {
        None => None,
        Some("through") => Some(Verdict::Through),
        Some("lost") => Some(Verdict::Lost),
        Some(other) => panic!("unknown verdict: {other}"),
    }
}

fn f64_slice(value: &Value) -> Vec<f64> {
    value
        .as_array()
        .unwrap()
        .iter()
        .map(|one| one.as_f64().unwrap())
        .collect()
}

fn assert_near(got: f64, want: f64, what: &str) {
    assert!(
        (got - want).abs() < EPS,
        "{what}: got {got}, want {want}, diff {}",
        (got - want).abs()
    );
}

#[test]
fn the_recording_is_whole() {
    let all = recorded();
    for (part, count) in [
        ("sequence", 14),
        ("loudness", 20),
        ("tune", 60),
        ("expected", 20),
        ("gone", 30),
        ("readers", 24),
        ("results", 12),
    ] {
        assert_eq!(all[part].as_array().unwrap().len(), count, "{part}");
    }
}

#[test]
fn sequence_matches_recording() {
    let all = recorded();
    for entry in all["sequence"].as_array().unwrap() {
        let at = entry["at"].as_u64().unwrap() as usize;
        let want_guests: Vec<Guest> = entry["guests"]
            .as_array()
            .unwrap()
            .iter()
            .map(|name| guest_from_name(name.as_str().unwrap()))
            .collect();
        let want_comer = entry["comer"].as_str().map(guest_from_name);
        assert_eq!(guests_at(at), want_guests, "guests_at({at})");
        assert_eq!(comer(at), want_comer, "comer({at})");
    }
}

#[test]
fn shares_match_recording() {
    let all = recorded();
    for n in 1..=5 {
        let got = shares(&Guest::ALL[..n]);
        let want = all["shares"][n.to_string()].as_object().unwrap();
        assert_eq!(got.len(), want.len(), "shares({n}) len");
        for (guest, share) in got {
            let expected_share = want[guest.name()].as_f64().unwrap();
            assert_near(
                share,
                expected_share,
                &format!("shares({n}) {}", guest.name()),
            );
        }
    }
}

#[test]
fn loudness_matches_recording() {
    let all = recorded();
    for (i, entry) in all["loudness"].as_array().unwrap().iter().enumerate() {
        let levels = f64_slice(&entry["levels"]);
        assert_near(
            mean(&levels),
            entry["mean"].as_f64().unwrap(),
            &format!("loudness[{i}].mean"),
        );
        assert_near(
            percentile(&levels, 0.5),
            entry["half"].as_f64().unwrap(),
            &format!("loudness[{i}].half"),
        );
        assert_near(
            percentile(&levels, 0.9),
            entry["most"].as_f64().unwrap(),
            &format!("loudness[{i}].most"),
        );
        let measured = measure(&levels);
        assert_near(
            measured.voice,
            entry["measure"]["voice"].as_f64().unwrap(),
            &format!("loudness[{i}].measure.voice"),
        );
        assert_near(
            measured.room,
            entry["measure"]["room"].as_f64().unwrap(),
            &format!("loudness[{i}].measure.room"),
        );
        assert_near(
            measured.spoken,
            entry["measure"]["spoken"].as_f64().unwrap(),
            &format!("loudness[{i}].measure.spoken"),
        );
    }
}

#[test]
fn tune_matches_recording() {
    let all = recorded();
    for (i, entry) in all["tune"].as_array().unwrap().iter().enumerate() {
        let given = &entry["given"];
        let gives = &entry["gives"];
        let got = tune(
            given["heard"].as_f64().unwrap(),
            given["room"].as_f64().unwrap(),
            given["voice"].as_f64().unwrap(),
            given["volume"].as_f64().unwrap(),
            given["under"].as_f64().unwrap(),
        );
        assert_eq!(
            got.is_there,
            gives["isThere"].as_bool().unwrap(),
            "tune[{i}].is_there"
        );
        assert_near(
            got.volume,
            gives["volume"].as_f64().unwrap(),
            &format!("tune[{i}].volume"),
        );
        assert_eq!(
            got.is_enough,
            gives["isEnough"].as_bool().unwrap(),
            "tune[{i}].is_enough"
        );
    }
}

#[test]
fn expected_matches_recording() {
    let all = recorded();
    for (i, entry) in all["expected"].as_array().unwrap().iter().enumerate() {
        let played = f64_slice(&entry["played"]);
        let way = entry["way"].as_f64().unwrap();
        let room = entry["room"].as_f64().unwrap();
        let want = entry["gives"].as_f64().unwrap();
        assert_near(
            expected(&played, way, room),
            want,
            &format!("expected[{i}]"),
        );
    }
}

#[test]
fn gone_matches_recording() {
    let all = recorded();
    for (i, entry) in all["gone"].as_array().unwrap().iter().enumerate() {
        let given = &entry["given"];
        let heard = f64_slice(&given["heard"]);
        let wanted = given["wanted"].as_f64().unwrap();
        let room = given["room"].as_f64().unwrap();
        let want = entry["gives"].as_bool().unwrap();
        assert_eq!(are_gone(&heard, wanted, room), want, "gone[{i}]");
    }
}

#[test]
fn readers_match_recording_frame_by_frame() {
    let all = recorded();
    for (i, entry) in all["readers"].as_array().unwrap().iter().enumerate() {
        let text = entry["text"].as_str().unwrap();
        let pace = entry["pace"].as_f64();
        let is_quiet = entry["isQuiet"].as_bool().unwrap();
        let mut reader = Reader::new(text, pace);
        let frames = entry["frames"].as_array().unwrap();
        for (f, frame) in frames.iter().enumerate() {
            let level = frame["level"].as_f64().unwrap();
            let noise = frame["noise"].as_f64().unwrap();
            reader.feed(level, noise, is_quiet);
            let tag = format!("readers[{i}].frames[{f}]");
            assert_near(
                reader.heard(),
                frame["heard"].as_f64().unwrap(),
                &format!("{tag}.heard"),
            );
            assert_near(
                reader.still(),
                frame["still"].as_f64().unwrap(),
                &format!("{tag}.still"),
            );
            assert_eq!(
                reader.is_voice(),
                frame["isVoice"].as_bool().unwrap(),
                "{tag}.is_voice"
            );
            assert_near(
                reader.part(),
                frame["part"].as_f64().unwrap(),
                &format!("{tag}.part"),
            );
            assert_eq!(
                reader.inked(),
                frame["inked"].as_u64().unwrap() as usize,
                "{tag}.inked"
            );
            assert_eq!(
                reader.verdict(),
                verdict_from_value(&frame["verdict"]),
                "{tag}.verdict"
            );
            assert_near(
                reader.height(),
                frame["height"].as_f64().unwrap(),
                &format!("{tag}.height"),
            );
        }
        match entry["read"].as_f64() {
            Some(want_read) => {
                assert!(reader.heard() > 0.0, "readers[{i}] expected heard > 0");
                assert_near(reader.read(), want_read, &format!("readers[{i}].read"));
            }
            None => {
                assert_eq!(reader.heard(), 0.0, "readers[{i}] expected heard == 0");
            }
        }
    }
}

#[test]
fn results_match_recording() {
    let all = recorded();
    for (i, entry) in all["results"].as_array().unwrap().iter().enumerate() {
        let verdicts: Vec<Verdict> = entry["lines"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| verdict_from_value(v).unwrap())
            .collect();
        let gives = &entry["gives"];
        let got = result(&verdicts);
        assert_eq!(
            got.through,
            gives["through"].as_u64().unwrap() as usize,
            "results[{i}].through"
        );
        assert_eq!(
            got.of,
            gives["of"].as_u64().unwrap() as usize,
            "results[{i}].of"
        );
        let want_beaten: Vec<Guest> = gives["beaten"]
            .as_array()
            .unwrap()
            .iter()
            .map(|name| guest_from_name(name.as_str().unwrap()))
            .collect();
        assert_eq!(got.beaten, want_beaten, "results[{i}].beaten");
    }
}
