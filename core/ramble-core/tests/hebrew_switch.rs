//! Same cases as HebrewSwitchPolicyTests.swift.
use ramble_core::hebrew::{Availability, HebrewSwitchPolicy, Reading, Step};

const READY: Availability = Availability {
    enabled: true,
    voice_ready: true,
    hebrew_ready: true,
    can_restore: true,
};

fn started(samples: usize) -> HebrewSwitchPolicy {
    let mut p = HebrewSwitchPolicy::default();
    p.begin(1, samples, READY);
    p
}

fn route(all: f64, supported: f64, samples: usize) -> HebrewSwitchPolicy {
    let mut p = started(samples);
    p.detected(1, Some((all, supported)));
    p
}

fn reading(text: &str, token: f64) -> Option<Reading> {
    Some(Reading::new(text, &[token]))
}

fn empty() -> Option<Reading> {
    Some(Reading::new("", &[]))
}

fn checked(voice: Option<Reading>) -> HebrewSwitchPolicy {
    let mut p = route(0.10, 0.60, 48000);
    p.heard_voice(1, voice, 100.0, 110.0);
    p
}

#[test]
fn readiness_before_detection() {
    for flags in [
        Availability {
            enabled: false,
            ..READY
        },
        Availability {
            voice_ready: false,
            ..READY
        },
        Availability {
            hebrew_ready: false,
            ..READY
        },
        Availability {
            can_restore: false,
            ..READY
        },
    ] {
        let mut p = HebrewSwitchPolicy::default();
        p.begin(1, 48000, flags);
        assert_eq!(p.step(), Step::ReadVoice);
    }
    assert_eq!(started(15999).step(), Step::ReadVoice);
    assert_eq!(started(16000).step(), Step::Detect(16000));
    let mut p = started(600000);
    assert_eq!(p.step(), Step::Detect(48000));
    p.detected(1, None);
    assert_eq!(p.step(), Step::ReadVoice);
}

#[test]
fn probability_and_duration_boundaries() {
    assert_eq!(route(0.85, 1.0, 31999).step(), Step::CheckVoice(448_000));
    assert_eq!(route(0.849999, 1.0, 31999).step(), Step::ReadVoice);
    assert_eq!(route(0.85, 0.85, 32000).step(), Step::ReadHebrew(None));
    assert_eq!(route(0.8499999, 0.9, 32000).step(), Step::ReadHebrew(None));
    assert_eq!(route(0.01, 0.20, 32000).step(), Step::CheckVoice(448_000));
    assert_eq!(route(0.009999, 0.20, 32000).step(), Step::ReadVoice);
    assert_eq!(route(0.01, 0.199999, 32000).step(), Step::ReadVoice);
    for bad in [f64::NAN, f64::INFINITY, -1.0, 1.01] {
        assert_eq!(route(bad, 1.0, 32000).step(), Step::ReadVoice);
        assert_eq!(route(0.9, bad, 32000).step(), Step::ReadVoice);
    }
    assert_eq!(route(0.92, 0.9, 32000).step(), Step::ReadVoice);
}

#[test]
fn successful_empty_is_different_from_failure() {
    assert_eq!(checked(None).step(), Step::Retry);
    assert_eq!(checked(empty()).step(), Step::ReadHebrew(Some(149.0)));
    assert_eq!(checked(Some(Reading::new(" ", &[]))).step(), Step::Retry);
    // Mean .95 vetoes a switch even when the log mean is below -.07.
    let mut tokens = [1.0; 12];
    tokens[0] = 0.4;
    for voice in [
        Some(Reading::new("word", &[])),
        reading("word", f64::NAN),
        reading("word", 0.95),
        reading("word", 0.94),
        Some(Reading::new("word", &tokens)),
    ] {
        assert_eq!(checked(voice).step(), Step::UseVoice);
    }
    for (duration, elapsed) in [(f64::NAN, 110.0), (100.0, 150.0)] {
        let mut p = route(0.10, 0.6, 48000);
        p.heard_voice(1, reading("word", 0.85), duration, elapsed);
        assert_eq!(p.step(), Step::UseVoice);
    }
    let mut p = route(0.10, 0.6, 48000);
    p.heard_voice(1, empty(), 0.0, 0.0);
    assert_eq!(p.step(), Step::Retry);
}

#[test]
fn recovery_lost_while_checking_and_after_empty_voice() {
    let mut p = checked(reading("word", 0.85));
    p.heard_hebrew(1, reading("שלום", 0.99), 125.0, false);
    assert_eq!(p.step(), Step::UseVoice);
    let mut q = checked(empty());
    q.heard_hebrew(1, reading("שלום", 0.99), 125.0, true);
    q.undo(1);
    assert_eq!(q.step(), Step::ReadVoice);
    q.heard_voice(1, empty(), 100.0, 240.0);
    assert_eq!(q.step(), Step::Retry);
}

#[test]
fn direct_requires_hebrew_letters_and_recovery() {
    for bad in [
        None,
        empty(),
        reading("abc א", 1.0),
        reading("...", 1.0),
        reading("א", f64::NAN),
    ] {
        let mut p = route(0.85, 1.0, 48000);
        p.heard_hebrew(1, bad, 10.0, true);
        assert_eq!(p.step(), Step::ReadVoice);
    }
    let mut p = route(0.85, 1.0, 48000);
    p.heard_hebrew(1, reading("שלום", 0.99), 10.0, false);
    assert_eq!(p.step(), Step::ReadVoice);
    let mut q = route(0.85, 1.0, 48000);
    q.heard_hebrew(1, reading("אֶ a!", 0.5), 10.0, true);
    assert_eq!(q.step(), Step::UseHebrew);
    q.undo(1);
    assert_eq!(q.step(), Step::ReadVoice);
}

#[test]
fn border_needs_both_confidence_and_gain() {
    let mut low_log = [1.0; 11];
    low_log[0] = 0.0;
    for bad in [
        None,
        empty(),
        reading("hello", 1.0),
        reading("א", 0.899999),
        Some(Reading::new("א", &low_log)),
    ] {
        let mut p = checked(reading("word", 0.85));
        p.heard_hebrew(1, bad, 140.0, true);
        assert_eq!(p.step(), Step::UseVoice);
    }
    let mut p = checked(reading("word", 0.92));
    p.heard_hebrew(1, reading("א", 0.95), 130.0, true);
    assert_eq!(p.step(), Step::UseVoice);
    let mut q = checked(empty());
    q.heard_hebrew(1, reading("א", 0.90), 149.0, true);
    assert_eq!(q.step(), Step::UseHebrew);
}

#[test]
fn deadline_and_old_replies_cannot_replace_voice() {
    for elapsed in [149.001, f64::NAN, 109.0] {
        let mut p = checked(reading("word", 0.85));
        p.heard_hebrew(1, reading("שלום", 0.99), elapsed, true);
        assert_eq!(p.step(), Step::UseVoice);
    }
    let mut p = checked(empty());
    p.heard_hebrew(1, None, 149.0, true);
    p.heard_hebrew(1, reading("שלום", 0.99), 149.0, true);
    assert_eq!(p.step(), Step::Retry);
    p.begin(2, 32000, READY);
    p.detected(1, Some((1.0, 1.0)));
    assert_eq!(p.step(), Step::Detect(32000));
    p.discard(2);
    p.detected(2, Some((1.0, 1.0)));
    assert_eq!(p.step(), Step::Idle);
}

#[test]
fn undo_uses_same_take_and_pauses_until_new_session() {
    let mut p = checked(reading("word", 0.85));
    p.heard_hebrew(1, reading("שלום", 0.99), 149.0, true);
    p.undo(2);
    assert_eq!(p.step(), Step::UseHebrew);
    p.undo(1);
    assert_eq!(p.step(), Step::UseVoice);
    p.discard(1);
    p.begin(2, 48000, READY);
    assert_eq!(p.step(), Step::ReadVoice);
    p.heard_voice(2, empty(), 100.0, 100.0);
    assert_eq!(p.step(), Step::Retry);
}
