use ramble_core::draft_hold::{
    decide, DraftHoldConfig, DraftHoldDecision, DraftHoldInput, DraftHoldReason,
};
use serde::Deserialize;
use std::path::PathBuf;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DraftHoldFixtures {
    cases: Vec<DraftHoldCase>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DraftHoldCase {
    name: String,
    input: DraftHoldInput,
    config: Option<DraftHoldConfig>,
    expected_kind: String,
    expected_reason: Option<DraftHoldReason>,
}

#[test]
fn draft_hold_rule_matches_swift_conformance_fixtures() {
    let path =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../conformance/fixtures/draft-hold.json");
    let raw =
        std::fs::read_to_string(&path).expect("draft-hold.json conformance fixture must exist");
    let fixtures: DraftHoldFixtures =
        serde_json::from_str(&raw).expect("valid draft-hold conformance json");
    assert!(!fixtures.cases.is_empty());

    for tc in &fixtures.cases {
        let cfg = tc.config.unwrap_or_default();
        let got = decide(&tc.input, &cfg);
        let want = match tc.expected_kind.as_str() {
            "paste" => DraftHoldDecision::Paste,
            "holdForReview" => DraftHoldDecision::HoldForReview(
                tc.expected_reason
                    .expect("holdForReview fixture must include expectedReason"),
            ),
            "silent" => DraftHoldDecision::Silent,
            other => panic!("unexpected expectedKind `{other}` in case `{}`", tc.name),
        };
        assert_eq!(
            got, want,
            "draft_hold conformance mismatch on `{}`",
            tc.name
        );
    }
}
