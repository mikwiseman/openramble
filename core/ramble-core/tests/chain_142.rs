use ramble_core::chain::{TakeDeadline, SAMPLE_RATE};
use ramble_core::empty_take::*;
use ramble_core::voice_lock::{VoiceLockKeepReason, VoiceLockWordFilterResult};

#[test]
fn key_up_anchors_every_wait_including_an_unsuccessful_cleaner() {
    let clean = TakeDeadline::new(100, true);
    assert_eq!(clean.end, 1400);
    assert_eq!(clean.english(1370, None, SAMPLE_RATE), 1400);
    assert_eq!(clean.second(10 * SAMPLE_RATE), 1200);
    let dry = TakeDeadline::new(100, false);
    assert_eq!(dry.end, 2600);
    assert_eq!(dry.english(2400, None, 30 * SAMPLE_RATE), 2600);
    assert_eq!(dry.english(2400, Some(900), 30 * SAMPLE_RATE + 1), 1250);
    assert_eq!(dry.second(90 * SAMPLE_RATE), 2000);
    assert_eq!(TakeDeadline::new(u64::MAX, true).end, u64::MAX);
}

#[test]
fn keep_quiet_but_not_dead_audio_at_one_wav_step() {
    assert!(!heard_only_silence(&[]));
    assert!(heard_only_silence(&[0., 0.019]));
    assert!(heard_only_silence(&[0.001; 160]));
    assert!(heard_only_silence(&[-1.; 160]));
    assert!(!heard_only_silence(&[0.003; 160]));
    let mut block = [0.; 160];
    block[159] = 1. / 32768.;
    assert!(!heard_only_silence(&block));
}

#[test]
fn only_a_short_hold_with_sound_needs_a_longer_hold() {
    use std::time::Duration;
    let sound = [0.0008, -0.0008].repeat(2_800);
    let suggest = |recorded: usize, held| {
        should_suggest_longer_hold(Duration::from_millis(held), &sound[..recorded * 16], 16_000)
    };
    assert!(!suggest(0, 300));
    assert!(!suggest(249, 300));
    assert!(!suggest(300, 249));
    assert!(suggest(250, 250));
    assert!(suggest(300, 300));
    assert!(suggest(349, 1_499));
    assert!(!suggest(350, 350));
    assert!(!suggest(300, 1_500));
    assert!(!should_suggest_longer_hold(
        Duration::from_millis(300),
        &[0.; 4_800],
        16_000
    ));
}

fn earlier(evidence: Evidence<'_>) -> Candidate<'_> {
    Candidate {
        has_content: true,
        reading: Reading::Plain,
        conditioned: true,
        evidence,
    }
}

#[test]
fn intentional_empty_never_reopens_or_restores_a_stranger() {
    let candidate = earlier(Evidence::Mouth(true));
    for cause in [Cause::Stranger, Cause::LockUnavailable, Cause::Cleanup] {
        assert_eq!(
            decide(false, cause, true, &[candidate]),
            Decision::StayEmpty {
                keep_for_unlock: cause != Cause::Cleanup
            }
        );
        assert_eq!(decide(true, cause, true, &[candidate]), Decision::KeepFinal);
    }
}

#[test]
fn tail_needs_proof_and_keeps_only_the_verified_words() {
    let unlocked = earlier(Evidence::Unavailable);
    let all = Decision::Restore {
        index: 0,
        subset: None,
    };
    assert_eq!(decide(false, Cause::StreamedTail, false, &[unlocked]), all);
    let empty = Decision::StayEmpty {
        keep_for_unlock: true,
    };
    assert_eq!(decide(false, Cause::StreamedTail, true, &[unlocked]), empty);
    for reason in [
        VoiceLockKeepReason::TooShort,
        VoiceLockKeepReason::TooQuiet,
        VoiceLockKeepReason::WhisperProfile,
        VoiceLockKeepReason::SimilarityUnavailable,
        VoiceLockKeepReason::MicrophoneChanged,
    ] {
        let verdict = VoiceLockWordFilterResult::PassThrough(reason);
        assert_eq!(
            decide(
                false,
                Cause::StreamedTail,
                true,
                &[earlier(Evidence::Filter(&verdict))]
            ),
            empty
        );
    }
    let subset = VoiceLockWordFilterResult::KeepSubset {
        kept_indices: vec![1],
    };
    let c = earlier(Evidence::Filter(&subset));
    assert_eq!(
        decide(false, Cause::StreamedTail, true, &[c]),
        Decision::Restore {
            index: 0,
            subset: Some(&[1])
        }
    );
    let proof = VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::SpeakerMatched);
    assert_eq!(
        decide(
            false,
            Cause::ModelFailedOrLate,
            true,
            &[earlier(Evidence::Filter(&proof))]
        ),
        all
    );
}

#[test]
fn whisper_requires_whole_proof_if_not_conditioned_and_helper_cannot_claim_silence() {
    let empty = Decision::StayEmpty {
        keep_for_unlock: true,
    };
    let all = Decision::Restore {
        index: 0,
        subset: None,
    };
    let mut c = earlier(Evidence::Spoken {
        whole: Some(f32::NAN),
        best_window: Some(0.20),
    });
    assert_eq!(decide(false, Cause::Whisper, true, &[c]), all);
    c.conditioned = false;
    assert_eq!(decide(false, Cause::Whisper, true, &[c]), empty);
    c.evidence = Evidence::Spoken {
        whole: Some(0.20),
        best_window: None,
    };
    assert_eq!(decide(false, Cause::Whisper, true, &[c]), all);
    assert_eq!(decide(false, Cause::Eyes, true, &[c]), empty);
    let mut helper = earlier(Evidence::Unavailable);
    helper.reading = Reading::Helper;
    assert_eq!(
        decide(false, Cause::CleanerOrHelper, true, &[helper]),
        empty
    );
    assert_eq!(
        decide(false, Cause::CleanerOrHelper, true, &[helper, c]),
        Decision::Restore {
            index: 1,
            subset: None
        }
    );
}

#[test]
fn an_unmeasured_machine_keeps_its_existing_second_reader_when_off() {
    use ramble_core::slow_machine::{ChainTier, TakeChainPolicy};
    for tier in [
        ChainTier::VoiceOnly,
        ChainTier::RussianHelperOnly,
        ChainTier::NoCleaner,
        ChainTier::Full,
    ] {
        let disabled = TakeChainPolicy::for_take(tier, false);
        assert!(!disabled.enabled());
        assert!(!disabled.may_use_russian_helper());
        assert!(!disabled.may_use_voice_cleaner());
        assert!(!disabled.may_use_english_helper());
        assert_eq!(disabled.second_reader_tier(), ChainTier::Full);
        assert_eq!(
            TakeChainPolicy::for_take(tier, true).second_reader_tier(),
            tier
        );
    }
}
