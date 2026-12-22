//! What file mode writes, and the server's `output_format=openramble`.

use std::ops::Range;

use ramble_engine::Recognized;
use serde_json::json;

/// The longest subtitle: two lines of 42 letters for six seconds.
const CUE_LETTERS: usize = 84;
const CUE_LINE: usize = 42;
const CUE_SECONDS: f64 = 6.0;
/// A pause this long between two words starts a new subtitle.
const CUE_PAUSE: f64 = 0.8;

/// One piece of transcript, with times in seconds of the file.
#[derive(Debug, Clone, PartialEq)]
pub struct Segment {
    pub start: f64,
    pub end: f64,
    /// The `--segments` span it came from, if it had a label.
    pub label: Option<String>,
    pub text: String,
    pub words: Vec<Said>,
}

/// One word, with times in seconds of the file.
#[derive(Debug, Clone, PartialEq)]
pub struct Said {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

/// Pieces (in samples, each with its span's index) and what the engine heard
/// in them, as segments carrying their span's label, in the order they were
/// said: spans can overlap. Pieces with no words are left out.
pub fn segments(
    pieces: &[(Range<u64>, usize)],
    labels: &[Option<String>],
    recognized: &[Recognized],
) -> Vec<Segment> {
    let mut segments: Vec<_> = pieces
        .iter()
        .zip(recognized)
        .filter_map(|((range, span), heard)| {
            let text = heard.text.trim();
            let start = range.start as f64 / 16_000.0;
            (!text.is_empty()).then(|| Segment {
                start,
                end: range.end as f64 / 16_000.0,
                label: labels.get(*span).cloned().flatten(),
                text: text.to_string(),
                words: heard
                    .words
                    .iter()
                    .map(|word| Said {
                        start: start + f64::from(word.start_ms) / 1000.0,
                        end: start + f64::from(word.end_ms) / 1000.0,
                        text: word.text.clone(),
                    })
                    .collect(),
            })
        })
        .collect();
    segments.sort_by(|one, other| one.start.total_cmp(&other.start));
    segments
}

/// The whole text: the segments joined by single spaces.
pub fn joined(segments: &[Segment]) -> String {
    segments
        .iter()
        .map(|segment| segment.text.as_str())
        .collect::<Vec<_>>()
        .join(" ")
}

/// `{"model","duration","elapsed","segments":[{"start","end","label","text"}],"text"}`
pub fn json(model: &str, duration: f64, elapsed: f64, segments: &[Segment]) -> serde_json::Value {
    let rows: Vec<_> = segments
        .iter()
        .map(|s| json!({"start": s.start, "end": s.end, "label": s.label, "text": s.text}))
        .collect();
    json!({
        "model": model,
        "duration": duration,
        "elapsed": elapsed,
        "segments": rows,
        "text": joined(segments),
    })
}

/// `[hh:mm:ss] label: text` lines.
pub fn text(segments: &[Segment]) -> String {
    segments
        .iter()
        .map(|s| match &s.label {
            Some(label) => format!("[{}] {label}: {}\n", clock(s.start, false), s.text),
            None => format!("[{}] {}\n", clock(s.start, false), s.text),
        })
        .collect()
}

/// Subtitles, cut from the words exactly as the Mac's command line cuts them
/// (`TranscriptFormat.swift`). A subtitle never holds two labels, and two of
/// them are there at once where two people speak at once.
pub fn srt(segments: &[Segment], duration: f64) -> String {
    let mut cues: Vec<(Option<&str>, Vec<Said>)> = Vec::new();
    let mut letters = 0;
    for segment in segments {
        let label = segment.label.as_deref();
        let whole = [Said {
            start: segment.start,
            end: segment.end,
            text: segment.text.clone(),
        }];
        let words = match segment.words.as_slice() {
            [] => &whole[..],
            words => words,
        };
        for word in words {
            let long = word.text.chars().count() + 1;
            let fits = cues.last().is_some_and(|(speaker, cue)| {
                *speaker == label
                    && letters + long <= CUE_LETTERS
                    && word.end - cue[0].start <= CUE_SECONDS
                    && word.start - cue[cue.len() - 1].end <= CUE_PAUSE
            });
            match cues.last_mut() {
                Some((_, cue)) if fits => cue.push(word.clone()),
                _ => {
                    cues.push((label, vec![word.clone()]));
                    letters = 0;
                }
            }
            letters += long;
        }
    }
    cues.sort_by(|(_, one), (_, other)| one[0].start.total_cmp(&other[0].start));
    let mut out = String::new();
    for (index, (label, cue)) in cues.iter().enumerate() {
        let last = &cue[cue.len() - 1];
        let start = cue[0].start.min((duration - 0.001).max(0.0));
        // The next one ends it, but not before its last word has begun.
        let next = cues[index + 1..]
            .iter()
            .map(|(_, cue)| cue[0].start)
            .find(|next| *next > last.start)
            .unwrap_or(duration);
        let end = last.end.max(last.start + 0.08).min(next);
        let end = end.max(start + 0.001).min(duration);
        out.push_str(&format!(
            "{}\n{} --> {}\n",
            index + 1,
            clock(start, true),
            clock(end, true)
        ));
        let mut line = label.map_or(String::new(), |label| format!("{label}:"));
        for word in cue {
            if line.chars().count() + word.text.chars().count() + 1 > CUE_LINE && !line.is_empty() {
                out.push_str(&line);
                out.push('\n');
                line.clear();
            }
            if !line.is_empty() {
                line.push(' ');
            }
            line.push_str(&word.text);
        }
        out.push_str(&line);
        out.push_str("\n\n");
    }
    out
}

fn clock(seconds: f64, srt: bool) -> String {
    let ms = (seconds.max(0.0) * 1000.0).round() as u64;
    let (h, m, s, rest) = (ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000);
    if srt {
        format!("{h:02}:{m:02}:{s:02},{rest:03}")
    } else {
        format!("{h:02}:{m:02}:{s:02}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn said(start: f64, end: f64, text: &str) -> Said {
        Said {
            start,
            end,
            text: text.into(),
        }
    }

    fn segments() -> Vec<Segment> {
        vec![
            Segment {
                start: 1.5,
                end: 4.25,
                label: Some("Anna".into()),
                text: "Hello there.".into(),
                words: vec![said(1.5, 2.0, "Hello"), said(2.1, 2.6, "there.")],
            },
            Segment {
                start: 3725.0,
                end: 3730.5,
                label: None,
                text: "Bye.".into(),
                words: Vec::new(),
            },
        ]
    }

    #[test]
    fn the_json_has_exactly_the_documented_shape() {
        let value = json("parakeet-ultra-Q4_K_M", 3731.0, 12.5, &segments());
        let mut keys: Vec<&str> = value
            .as_object()
            .unwrap()
            .keys()
            .map(String::as_str)
            .collect();
        keys.sort();
        assert_eq!(keys, ["duration", "elapsed", "model", "segments", "text"]);
        assert_eq!(value["model"], "parakeet-ultra-Q4_K_M");
        assert_eq!(value["text"], "Hello there. Bye.");
        let row = value["segments"][0].as_object().unwrap();
        let mut keys: Vec<&str> = row.keys().map(String::as_str).collect();
        keys.sort();
        assert_eq!(keys, ["end", "label", "start", "text"]);
        assert_eq!(value["segments"][0]["label"], "Anna");
        assert!(value["segments"][1]["label"].is_null());
        assert_eq!(value["segments"][1]["start"], 3725.0);
    }

    #[test]
    fn pieces_keep_their_span_labels_and_empty_pieces_go() {
        let heard = |text: &str| Recognized {
            text: text.into(),
            words: vec![ramble_engine::Word {
                text: text.trim().into(),
                start_ms: 250,
                end_ms: 500,
            }],
            ..Default::default()
        };
        let pieces = [
            (16_000..48_000, 1),
            (48_000..64_000, 1),
            (80_000..96_000, 0),
        ];
        let labels = [None, Some("Boris".to_string())];
        let built = super::segments(
            &pieces,
            &labels,
            &[heard(" Hello. "), heard("  "), heard("Hi.")],
        );
        assert_eq!(
            built,
            vec![
                Segment {
                    start: 1.0,
                    end: 3.0,
                    label: Some("Boris".into()),
                    text: "Hello.".into(),
                    words: vec![said(1.25, 1.5, "Hello.")],
                },
                Segment {
                    start: 5.0,
                    end: 6.0,
                    label: None,
                    text: "Hi.".into(),
                    words: vec![said(5.25, 5.5, "Hi.")],
                },
            ]
        );
    }

    #[test]
    fn text_and_subtitles_carry_times_and_labels() {
        assert_eq!(
            text(&segments()),
            "[00:00:01] Anna: Hello there.\n[01:02:05] Bye.\n"
        );
        assert_eq!(
            srt(&segments(), 3731.0),
            "1\n00:00:01,500 --> 00:00:02,600\nAnna: Hello there.\n\n\
             2\n01:02:05,000 --> 01:02:10,500\nBye.\n\n"
        );
        assert_eq!(srt(&[], 5.0), "");
    }

    /// Anna speaks for eleven seconds, and Mark answers in the middle.
    #[test]
    fn two_people_who_speak_at_once_are_both_there_to_read() {
        let turn = |label: &str, from: u32, to: u32| {
            let words: Vec<Said> = (from..to)
                .map(|second| said(second.into(), f64::from(second) + 0.9, label))
                .collect();
            Segment {
                start: from.into(),
                end: to.into(),
                label: Some(label.into()),
                text: vec![label; words.len()].join(" "),
                words,
            }
        };
        let both = [turn("Anna", 0, 11), turn("Mark", 3, 6)];
        let times: Vec<String> = srt(&both, 11.0)
            .lines()
            .filter(|line| line.contains("-->"))
            .map(str::to_string)
            .collect();
        assert_eq!(
            times,
            [
                "00:00:00,000 --> 00:00:05,900",
                "00:00:03,000 --> 00:00:05,900",
                "00:00:06,000 --> 00:00:10,900",
            ]
        );

        // Every format has them in the order they were said.
        let heard = |text: &str| Recognized {
            text: text.into(),
            ..Default::default()
        };
        let pieces = [(0..96_000, 0), (96_000..176_000, 0), (48_000..96_000, 1)];
        let labels = [Some("Anna".to_string()), Some("Mark".to_string())];
        let built = super::segments(
            &pieces,
            &labels,
            &[heard("One"), heard("three."), heard("Two,")],
        );
        assert_eq!(joined(&built), "One Two, three.");
        assert_eq!(built[1].label.as_deref(), Some("Mark"));
    }

    #[test]
    fn a_subtitle_is_short_enough_to_read() {
        let words: Vec<Said> = (0..60)
            .map(|at| {
                let start = f64::from(at) * 0.4 + if at < 30 { 0.0 } else { 2.0 };
                said(start, start + 0.3, "seasoned")
            })
            .collect();
        let whole = Segment {
            start: 0.0,
            end: 27.0,
            label: None,
            text: String::new(),
            words,
        };
        let out = srt(std::slice::from_ref(&whole), 27.0);
        let mut before = 0.0;
        let mut count = 0;
        for (index, cue) in out.trim_end().split("\n\n").enumerate() {
            let mut lines = cue.lines();
            assert_eq!(lines.next(), Some((index + 1).to_string().as_str()));
            let times: Vec<f64> = lines
                .next()
                .unwrap()
                .split(" --> ")
                .map(|time| {
                    let parts: Vec<f64> = time
                        .split([':', ','])
                        .map(|part| part.parse().unwrap())
                        .collect();
                    parts[0] * 3600.0 + parts[1] * 60.0 + parts[2] + parts[3] / 1000.0
                })
                .collect();
            assert!(times[0] >= before && times[1] > times[0] && times[1] - times[0] <= 6.0);
            before = times[1];
            let text: Vec<&str> = lines.collect();
            assert!((1..=3).contains(&text.len()), "{cue}");
            assert!(text.iter().all(|line| line.chars().count() <= CUE_LINE));
            count += text.join(" ").split(' ').count();
        }
        assert_eq!(count, 60, "no word is lost");
    }
}
