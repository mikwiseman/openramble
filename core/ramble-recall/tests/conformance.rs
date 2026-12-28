//! The cases that the Swift search is held to as well.

use ramble_recall::{find, Document, Hit, Span};
use serde_json::{json, Value};

/// The number of the text, then the words that are marked in it.
fn seen(hits: &[Hit]) -> Value {
    let one = |hit: &Hit| {
        let units: Vec<u16> = hit.snippet.encode_utf16().collect();
        let mut seen = vec![json!(hit.id.parse::<u64>().unwrap())];
        seen.extend(hit.matches.iter().map(|(from, to)| {
            json!(String::from_utf16(&units[*from..*to]).expect("whole letters"))
        }));
        Value::Array(seen)
    };
    hits.iter().map(one).collect()
}

#[test]
fn a_search_finds_what_the_swift_one_finds() {
    let cases: Value =
        serde_json::from_str(include_str!("../../conformance/corpus-recall.json")).unwrap();
    let library: Vec<Document> = (0..)
        .zip(cases["said"].as_array().unwrap())
        .map(|(at, text)| Document {
            id: at.to_string(),
            created_at_ms: 1_700_000_000_000 + at * 1000,
            text: text.as_str().unwrap().into(),
            ..Document::default()
        })
        .collect();
    let searches = cases["searches"].as_array().unwrap();
    assert!(searches.len() > 10);
    for case in searches {
        let found = find(&library, case["typed"].as_str().unwrap());
        assert_eq!(seen(&found.exact), case["exact"], "{}", case["typed"]);
        assert_eq!(seen(&found.related), case["related"], "{}", case["typed"]);
    }
    for case in cases["recordings"].as_array().unwrap() {
        let lines: Vec<String> = serde_json::from_value(case["lines"].clone()).unwrap();
        let mut recording = Document {
            text: case["text"]
                .as_str()
                .map_or_else(|| lines.join("\n"), String::from),
            spans: lines
                .iter()
                .enumerate()
                .map(|(i, text)| Span {
                    text: text.clone(),
                    start_ms: i as u64 * 1000,
                })
                .collect(),
            ..Document::default()
        };
        let typed = case["typed"].as_str().unwrap();
        let hit = &find(std::slice::from_ref(&recording), typed).exact[0];
        let line = case["line"].as_u64().unwrap();
        assert_eq!(hit.start_ms, Some(line * 1000), "{lines:?}");
        let prefix = lines[line as usize]
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        assert!(hit.snippet.starts_with(&prefix), "{}", hit.snippet);
        recording.spans.clear();
        let history = &find(&[recording], typed).exact[0];
        assert_eq!(history.start_ms, None);
        assert!(history.snippet.starts_with(&lines[0]));
    }
}
