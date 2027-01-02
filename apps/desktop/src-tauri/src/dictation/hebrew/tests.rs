use super::super::{Delivery, Sessions};
use super::*;
use crate::preferences::Retention;
use ramble_engine::{Engine, Recognized};
use std::path::Path;

fn delivery() -> Delivery {
    Delivery {
        paste: |text, _| {
            assert!(!text.trim().is_empty());
            Ok(())
        },
        copy: |_| panic!("unexpected clipboard write"),
        types_for_you: true,
    }
}

fn pcm(file: &Path) -> Vec<f32> {
    std::fs::read(file)
        .unwrap()
        .chunks_exact(2)
        .map(|pair| i16::from_le_bytes([pair[0], pair[1]]) as f32 / 32768.0)
        .collect()
}

fn load_voice(service: &Dictation) {
    let directory = service.store.engine_directory();
    let engine = Engine::load_with_threads(&directory, 2).unwrap();
    *service.engine.lock().unwrap() = Some((
        directory,
        Arc::new(Sessions {
            words: Dictation::for_dictation(engine),
            pause: Mutex::default(),
        }),
    ));
}

// The profile must be disposable. It contains Models/, a single 10 s Hebrew
// take as 16 kHz signed little endian mono samples, and optional detector cases.
#[test]
#[ignore = "needs RAMBLE_HEBREW_TEST with the three real models and public sound"]
fn local_models_through_key_release_and_back() {
    let dir = std::env::var_os("RAMBLE_HEBREW_TEST").unwrap();
    let root = Path::new(&dir);
    let service = Dictation::for_tests_in(root.to_path_buf(), delivery());
    let set = |mode| {
        service
            .preferences
            .update(|p| {
                p.hebrew = mode;
                p.keep_dictations = Retention::Never;
            })
            .unwrap()
    };
    set(HebrewMode::Off);
    assert_eq!(service.store.state(), ModelState::Ready);
    assert!(service.plan_hebrew().is_none());
    load_voice(&service);
    let files = Files::find(&root.join("Models"), true).unwrap();
    let ready = files.load(&service.hebrew.cache).unwrap();
    let sound = pcm(&root.join("he0.pcm"));
    let detector = ready.detector.as_ref().unwrap();
    for i in 0..10 {
        let name = format!("{}{i}.pcm", if i < 5 { "he" } else { "en" });
        let path = root.join(&name);
        if path.exists() {
            let input = pcm(&path);
            let start = Instant::now();
            let (all, supported) = detector.lock().unwrap().hebrew(&input[..PREFIX]).unwrap();
            eprintln!(
                "detector {name} {all:.6} {supported:.6} {:.3}",
                start.elapsed().as_secs_f64() * 1000.
            );
        }
    }
    // Warm both recognizers in the same sessions. No transcripts are printed.
    let warm = service.checked_voice(&sound[..PREFIX], None).unwrap();
    assert_eq!(
        warm.answer.recognized.text.is_empty(),
        warm.tokens.is_empty()
    );
    let warm = read_hebrew(&ready, &sound[..PREFIX], &AtomicBool::new(false)).unwrap();
    assert!(!warm.tokens.is_empty());
    let english = root.join("voice.pcm");
    if english.exists() {
        let speech = pcm(&english);
        for seconds in [5, 10] {
            let audio = &speech[..seconds * 16000];
            let mut first = None;
            for mode in [HebrewMode::Off, HebrewMode::Automatic] {
                set(mode);
                let capture = Capture::that_heard(audio);
                if mode == HebrewMode::Automatic {
                    service.listen_for_hebrew(service.plan_hebrew().unwrap(), &capture);
                    std::thread::sleep(Duration::from_secs(seconds as u64 - 3));
                }
                service.record_with(capture);
                let start = Instant::now();
                let outcome = service.finish(Duration::from_secs(seconds as u64), None);
                let ms = start.elapsed().as_secs_f64() * 1000.;
                let inserted = matches!(outcome, super::super::Outcome::Inserted);
                eprintln!("english {seconds} {mode:?} {ms:.3} inserted={inserted}");
                assert!(inserted && service.hebrew_offer().is_none());
                let last = service.last().as_ref().unwrap().1.clone();
                if let Some(old) = first {
                    assert!(last == old);
                }
                first = Some(last);
            }
        }
        set(HebrewMode::Off);
    }
    for seconds in [5, 10] {
        let audio = &sound[..seconds * 16_000];
        for mode in [HebrewMode::Off, HebrewMode::Automatic] {
            set(mode);
            let heard = Capture::that_heard(audio);
            if mode == HebrewMode::Automatic {
                service.listen_for_hebrew(service.plan_hebrew().unwrap(), &heard);
                // Simulate the time between the third second and release.
                std::thread::sleep(Duration::from_secs(seconds as u64 - 3));
            }
            service.record_with(heard);
            let start = Instant::now();
            let outcome = service.finish(Duration::from_secs(seconds as u64), None);
            let elapsed = start.elapsed().as_secs_f64() * 1000.;
            let inserted = matches!(outcome, super::super::Outcome::Inserted);
            let offer = service.hebrew_offer();
            eprintln!(
                "release {seconds} {mode:?} {elapsed:.3} inserted={inserted} offer={}",
                offer.is_some()
            );
            assert!(service.history.load().is_empty());
            if mode == HebrewMode::Off {
                let blank = matches!(outcome, super::super::Outcome::NothingRecognizedHeld);
                eprintln!("voice {seconds} blank={blank}");
                assert!(inserted || blank);
                assert!(offer.is_none());
                continue;
            }
            assert!(inserted);
            let (id, retry) = offer.unwrap();
            assert!(!retry);
            {
                let slot = service.hebrew.recovery.lock().unwrap();
                let backup = slot.as_ref().unwrap();
                assert!(backup.original.chars().any(|c| ('א'..='ת').contains(&c)));
                assert!(backup.samples == audio);
                assert!(backup.saved.voice.is_none());
            }
            if seconds == 5 {
                assert!(service.dismiss_hebrew(id));
            } else {
                assert!(service.not_hebrew(id));
                assert!(service.hebrew_paused());
                assert!(service.plan_hebrew().is_none());
                if let Some(w) = service.waiting() {
                    assert!(!w.words.trim().is_empty() && w.is_only_here());
                    assert!(service.hebrew_offer().is_none());
                    eprintln!("undo offered");
                } else {
                    assert_eq!(service.hebrew_offer(), Some((id, true)));
                    assert!(
                        service
                            .hebrew
                            .recovery
                            .lock()
                            .unwrap()
                            .as_ref()
                            .unwrap()
                            .samples
                            == audio
                    );
                    eprintln!("undo retry");
                }
                assert!(service.history.load().is_empty());
                set(HebrewMode::Always);
                assert!(service.plan_hebrew().unwrap().take.is_none());
            }
        }
    }
}

fn answer(text: &str) -> Answer {
    Answer {
        recognized: Recognized {
            text: text.into(),
            ..Default::default()
        },
        review: None,
        run: 1,
    }
}

fn score(text: &str, tokens: &[f64]) -> Scored {
    Scored {
        answer: answer(text),
        tokens: tokens.to_vec(),
        duration: Duration::from_millis(300),
    }
}

fn released() -> Instant {
    Instant::now() - Duration::from_millis(300)
}

fn ready() -> Availability {
    Availability {
        enabled: true,
        voice_ready: true,
        hebrew_ready: true,
        can_restore: true,
    }
}

fn proposal(s: &Switch, direct: bool) -> Take {
    let mut lease = Take::claim(&s.session).unwrap();
    lease.detect(&vec![0.; PREFIX + 1], ready(), |prefix| {
        assert_eq!(prefix.len(), PREFIX);
        Some((if direct { 0.95 } else { 0.3 }, 0.96))
    });
    assert!(lease.proposed());
    lease
}

fn good(_: Arc<AtomicBool>, _: usize) -> Option<(Scored, Option<Answer>)> {
    Some((score("שלום", &[0.99]), None))
}

fn weak(_: &[f32]) -> Result<Scored, EngineError> {
    Ok(score("one", &[0.80]))
}

#[test]
fn the_detector_gets_one_prefix_or_the_earlier_release_and_cancel_closes_it() {
    let (release, rx) = mpsc::channel();
    let mut n = 0;
    let sound = prefix(
        48_000,
        || {
            n += 1;
            vec![0.1; 48_000]
        },
        rx,
    )
    .unwrap();
    assert_eq!((sound.len(), n), (PREFIX, 3));
    drop(release);
    let (release, rx) = mpsc::channel();
    release.send(vec![0.2; 20_000]).unwrap();
    assert_eq!(prefix(16_000, || panic!(), rx).unwrap().len(), 20_000);
    let (release, rx) = mpsc::channel();
    drop(release);
    assert!(prefix(16_000, || panic!(), rx).is_none());
    let session = Switch::default();
    let mut take = Take::claim(&session.session).unwrap();
    take.detect(&vec![0.; 15_999], ready(), |_| panic!());
    assert!(!take.proposed());
}

#[test]
fn consent_both_models_and_recovery_are_needed_before_detection() {
    let s = Switch::default();
    for available in [
        Availability {
            enabled: false,
            ..ready()
        },
        Availability {
            voice_ready: false,
            ..ready()
        },
        Availability {
            hebrew_ready: false,
            ..ready()
        },
        Availability {
            can_restore: false,
            ..ready()
        },
    ] {
        let mut take = Take::claim(&s.session).unwrap();
        take.detect(&vec![0.; PREFIX], available, |_| panic!());
        assert!(!take.proposed());
    }
    for result in [
        None,
        Some((f64::NAN, 1.)),
        Some((0.3, 0.2)),
        Some((0.009, 0.99)),
    ] {
        let mut take = Take::claim(&s.session).unwrap();
        take.detect(&vec![0.; PREFIX], ready(), |_| result);
        assert!(!take.proposed());
    }
    let service = Dictation::for_tests(delivery());
    assert_eq!(service.preferences.get().hebrew, HebrewMode::Off);
    assert!(service.plan_hebrew().is_none());
    assert!(Files::find(&service.store.layout.root, true).is_none());
}

#[test]
fn the_check_uses_all_tokens_and_keeps_the_same_voice_result() {
    let audio = vec![0.; PREFIX];
    let mut take = proposal(&Switch::default(), false);
    let heard = take.decide(
        released(),
        &audio,
        |clip| {
            assert_eq!(clip.len(), PREFIX);
            // A word minimum would incorrectly offer Hebrew.
            Ok(score("one", &[0.83, 1., 1., 1.]))
        },
        |_, _| panic!(),
        || true,
    );
    assert!(matches!(heard, Choice::Voice(_)));
    let mut take = proposal(&Switch::default(), false);
    let heard = take.decide(released(), &audio, weak, good, || true);
    assert!(matches!(heard, Choice::Hebrew(_, Some(_))));
    assert_eq!(take.undo(), Step::UseVoice);
}

#[test]
fn a_direct_read_skips_voice_unless_rejected_or_recovery_is_lost() {
    let s = Switch::default();
    let audio = vec![0.; PREFIX];
    let mut take = proposal(&s, true);
    let heard = take.decide(Instant::now(), &audio, |_| panic!(), good, || true);
    assert!(matches!(heard, Choice::Hebrew(_, None)));
    assert_eq!(take.undo(), Step::ReadVoice);
    assert!(Take::claim(&s.session).is_none());
    let id = take.id;
    drop(take);
    let mut paused = Take::claim(&s.session).unwrap();
    assert_ne!(id, paused.id);
    paused.detect(&audio, ready(), |_| panic!());
    assert!(!paused.proposed());
    for candidate in [None, Some(score("one", &[1.])), Some(score("", &[]))] {
        let mut take = proposal(&Switch::default(), true);
        let heard = take.decide(
            Instant::now(),
            &audio,
            weak,
            move |_, _| Some((candidate?, None)),
            || true,
        );
        assert!(matches!(heard, Choice::Voice(_)));
    }
    let still_ready = AtomicBool::new(true);
    let mut take = proposal(&Switch::default(), true);
    let heard = take.decide(Instant::now(), &audio, weak, good, || {
        still_ready.swap(false, Ordering::Relaxed)
    });
    assert!(matches!(heard, Choice::Voice(_)));
}

#[test]
fn only_successful_silence_can_propose_hebrew_and_a_blank_fallback_needs_retry() {
    let audio = vec![0.; PREFIX];
    let run = |ok, valid| {
        let mut take = proposal(&Switch::default(), false);
        take.decide(
            released(),
            &audio,
            |_| {
                if ok {
                    Ok(score("", &[]))
                } else {
                    Err(EngineError::Cancelled)
                }
            },
            move |cancel, len| {
                assert!(ok);
                if valid {
                    good(cancel, len)
                } else {
                    None
                }
            },
            || true,
        )
    };
    assert!(matches!(run(false, true), Choice::Retry));
    assert!(matches!(run(true, false), Choice::Retry));
    assert!(matches!(run(true, true), Choice::Hebrew(_, None)));
}

#[test]
fn the_timer_never_joins_the_recognizer_or_publishes_a_late_answer() {
    let s = Switch::default();
    let mut take = proposal(&s, false);
    let (release, wait) = mpsc::channel();
    let (finished, late) = mpsc::channel();
    let start = released();
    let heard = take.decide(
        start,
        &vec![0.; PREFIX],
        weak,
        move |stop, n| {
            wait.recv_timeout(Duration::from_secs(3)).unwrap();
            finished.send(stop.load(Ordering::Acquire)).unwrap();
            good(stop, n)
        },
        || true,
    );
    assert!(matches!(heard, Choice::Voice(_)));
    assert!(start.elapsed() >= Duration::from_millis(447));
    assert!(start.elapsed() < Duration::from_secs(2));
    let old = take.id;
    drop(take);
    let current = proposal(&s, false);
    release.send(()).unwrap();
    assert!(late.recv_timeout(Duration::from_secs(1)).unwrap());
    assert_ne!(old, current.id);
    assert!(current.proposed());
}

#[test]
fn unfinished_detection_can_use_the_whole_budget() {
    let mut take = proposal(&Switch::default(), false);
    let start = Instant::now() - Duration::from_millis(500);
    let heard = take.decide(start, &vec![0.; PREFIX], weak, |_, _| panic!(), || true);
    assert!(matches!(heard, Choice::Voice(_)));
}

#[test]
fn a_window_never_stands_for_the_rest_of_a_recording() {
    let mut long = vec![0.; 448_001];
    long[448_000] = 1.;
    let check = |clip: &[f32]| {
        assert_eq!(clip.len(), 448_000);
        weak(clip)
    };
    for full in [false, true] {
        let mut take = proposal(&Switch::default(), false);
        let heard = take.decide(
            released(),
            &long,
            check,
            move |_, n| {
                assert_eq!(n, 448_000);
                Some((score("שלום", &[1.]), full.then(|| answer("שלום שם"))))
            },
            || true,
        );
        if full {
            assert!(matches!(heard, Choice::Hebrew(a,None) if a.recognized.text== "שלום שם"));
        } else {
            assert!(matches!(heard, Choice::Ordinary));
        }
    }
    assert_eq!(long[448_000], 1.);
}

fn recovery(service: &Dictation, direct: bool) -> u64 {
    let mut take = proposal(&service.hebrew, direct);
    let id = take.id;
    let sound = vec![0.1; PREFIX];
    let Choice::Hebrew(_, voice) = take.decide(released(), &sound, weak, good, || true) else {
        panic!("no proposal")
    };
    service.hebrew.remember(
        Backup { take, voice },
        "one",
        &sound,
        Some("device"),
        None,
        "שלום",
        true,
        None,
    );
    id
}

#[test]
fn the_saved_voice_reading_waits_beside_an_unverifiable_insertion() {
    let service = Dictation::for_tests(delivery());
    let id = recovery(&service, false);
    assert!(!service.not_hebrew(id + 1));
    assert!(!service.hebrew_paused());
    assert!(service.recover(id, |_, _| panic!()));
    assert!(service.hebrew_paused());
    assert!(service
        .waiting()
        .is_some_and(|w| w.is_only_here() && w.words.to_lowercase().contains("one")));
    assert!(!service.not_hebrew(id));
    assert!(service.hebrew_offer().is_none());
    assert!(!Dictation::for_tests(delivery()).hebrew_paused());
}

#[test]
fn retry_keeps_the_same_take_and_a_voice_lock_refusal_stays_private() {
    let service = Dictation::for_tests(delivery());
    let id = recovery(&service, true);
    for reread in [
        None,
        Some(answer("")),
        Some(Answer {
            review: Some(crate::stream::Review::Crowd),
            ..answer("one")
        }),
        Some(Answer {
            review: Some(crate::stream::Review::StrangerAlone),
            ..answer("one")
        }),
    ] {
        assert!(service.recover(id, |samples, device| {
            assert_eq!(device, Some("device"));
            assert!(samples.len() == PREFIX && samples.iter().all(|v| *v == 0.1));
            reread
        }));
        assert!(service.waiting().is_none());
        service.hebrew.next_press();
        assert_eq!(service.hebrew_offer(), Some((id, true)));
        assert!(Take::claim(&service.hebrew.session).is_none());
    }
    assert!(service.recover(id, |_, _| Some(answer("one"))));
    assert!(service.waiting().unwrap().is_only_here());
    assert!(service.hebrew_offer().is_none());
}

#[test]
fn accepting_or_deleting_the_take_retires_its_button() {
    let service = Dictation::for_tests(delivery());
    let id = recovery(&service, true);
    assert!(!service.dismiss_hebrew(id + 1));
    assert!(service.dismiss_hebrew(id));
    let another = recovery(&service, true);
    assert!(!service.not_hebrew(id));
    service.hebrew.forget(|name| name == "one");
    assert!(!service.not_hebrew(another));
    assert!(!service.hebrew_paused());
}

#[test]
fn a_replaced_hebrew_insertion_updates_history_through_the_writer() {
    let root = std::env::temp_dir().join(format!(
        "openramble-hebrew-replace-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(&root).unwrap();

    // History already holds the original Hebrew reading.
    let service = Dictation::for_tests_in(root.join("written"), delivery());
    service
        .history
        .record(
            "שלום",
            None,
            ramble_history::KEEP_ALL,
            ramble_history::ReferenceDate::now(),
            "one".into(),
        )
        .unwrap();
    service.note_last("one", "שלום");
    let id = recovery(&service, false);
    assert!(service.recover_with(
        id,
        |_, _| panic!(),
        |_, original, words| {
            assert_eq!(original, "שלום");
            assert!(words.to_lowercase().contains("one"));
            true
        },
    ));
    assert!(service.waiting().is_none());
    assert!(service.hebrew_offer().is_none());
    let corrected = service.last_dictation_text().unwrap();
    assert!(corrected.to_lowercase().contains("one"));
    assert_eq!(service.history.load()[0].text, corrected);
    // After restart (in-memory Last gone), Copy Last reads the corrected row.
    service.clear_last_dictation();
    assert_eq!(
        service.last_dictation_text().as_deref(),
        Some(corrected.as_str())
    );

    // Queued writer serializes the replacement behind the initial write.
    let queued = Dictation::for_tests_in(root.join("queued"), delivery());
    let (tx, rx) = mpsc::channel();
    queued.write_with(move |one| tx.send(one).unwrap());
    queued.write_soon(super::super::Landed(super::super::LandedWrite::New {
        stamp: super::super::Stamp {
            id: "one".into(),
            date: ramble_history::ReferenceDate::now(),
        },
        words: "שלום".into(),
        samples: vec![0.1; PREFIX],
        missing_words: false,
        files: None,
        take: queued.track_closed("one".into(), None),
    }));
    queued.note_last("one", "שלום");
    let id = recovery(&queued, false);
    assert!(queued.recover_with(id, |_, _| panic!(), |_, _, _| true));
    assert!(queued.history.load().is_empty());
    assert!(!queued.write_landed(rx.recv().unwrap()));
    assert_eq!(queued.history.load()[0].text, "שלום");
    assert!(queued.write_landed(rx.recv().unwrap()));
    assert_eq!(queued.history.load()[0].text, corrected);

    // A held row (disk write failed earlier) is updated in place too.
    let held_service = Dictation::for_tests_in(root.join("held"), delivery());
    held_service.hold(
        super::super::Stamp {
            id: "one".into(),
            date: ramble_history::ReferenceDate::now(),
        },
        "שלום",
        false,
        (&[0.1_f32; 160], ramble_audio::ENGINE_SAMPLE_RATE),
        &mut None,
    );
    let id = recovery(&held_service, false);
    assert!(held_service.recover_with(id, |_, _| panic!(), |_, _, _| true));
    assert_eq!(held_service.held.list()[0].text, corrected);

    // A row edited meanwhile is not overwritten.
    let edited = Dictation::for_tests_in(root.join("edited"), delivery());
    edited
        .history
        .record(
            "Edited.",
            None,
            ramble_history::KEEP_ALL,
            ramble_history::ReferenceDate::now(),
            "one".into(),
        )
        .unwrap();
    let id = recovery(&edited, false);
    assert!(edited.recover_with(id, |_, _| panic!(), |_, _, _| true));
    assert_eq!(edited.history.load()[0].text, "Edited.");

    // A row deleted before the queued replacement drains is never resurrected.
    let deleted = Dictation::for_tests_in(root.join("deleted"), delivery());
    let (tx, rx) = mpsc::channel();
    deleted.write_with(move |one| tx.send(one).unwrap());
    deleted
        .history
        .record(
            "שלום",
            None,
            ramble_history::KEEP_ALL,
            ramble_history::ReferenceDate::now(),
            "one".into(),
        )
        .unwrap();
    let id = recovery(&deleted, false);
    assert!(deleted.recover_with(id, |_, _| panic!(), |_, _, _| true));
    deleted.delete_all().unwrap();
    assert!(!deleted.write_landed(rx.recv().unwrap()));
    assert!(deleted.history.load().is_empty());
    assert!(deleted.held.list().is_empty());

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn a_manual_word_fix_is_never_overwritten_by_a_queued_hebrew_replacement() {
    let root = std::env::temp_dir().join(format!(
        "openramble-hebrew-fix-race-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(&root).unwrap();

    let service = Dictation::for_tests_in(root.clone(), delivery());
    let (tx, rx) = mpsc::channel();
    service.write_with(move |one| tx.send(one).unwrap());
    service
        .history
        .record(
            "שלום עולם",
            None,
            ramble_history::KEEP_ALL,
            ramble_history::ReferenceDate::now(),
            "one".into(),
        )
        .unwrap();
    service.note_last("one", "שלום עולם");

    let mut take = proposal(&service.hebrew, false);
    let take_id = take.id;
    let sound = vec![0.1; PREFIX];
    let Choice::Hebrew(_, voice) = take.decide(released(), &sound, weak, good, || true) else {
        panic!("no proposal")
    };
    service.hebrew.remember(
        Backup { take, voice },
        "one",
        &sound,
        Some("device"),
        None,
        "שלום עולם",
        true,
        None,
    );
    assert!(service.recover_with(take_id, |_, _| panic!(), |_, _, _| true));
    let queued_replace = rx.recv().unwrap();

    service.fix_word("one", 0, "Shalom").unwrap();
    assert_eq!(service.history.load()[0].text, "Shalom עולם");

    assert_eq!(
        service.write_landed_outcome(queued_replace),
        super::super::LandedOutcome::Unchanged
    );
    assert_eq!(service.history.load()[0].text, "Shalom עולם");
    assert!(service.hebrew_offer().is_none());

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn a_failed_history_replacement_reports_and_retries_without_reinserting() {
    let root = std::env::temp_dir().join(format!(
        "openramble-hebrew-retry-history-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(&root).unwrap();

    let service = Arc::new(Dictation::for_tests_in(root.clone(), delivery()));
    let (tx, rx) = mpsc::channel();
    service.write_with(move |one| tx.send(one).unwrap());
    service
        .history
        .record(
            "שלום",
            None,
            ramble_history::KEEP_ALL,
            ramble_history::ReferenceDate::now(),
            "one".into(),
        )
        .unwrap();
    service.note_last("one", "שלום");
    let block = crate::take::TakeBlock::new(|_| {});
    let runner = crate::runner::Runner::new(
        Arc::clone(&service),
        block,
        crate::adapters::hotkey::Hotkey::RightControl,
    );

    let take_id = recovery(&service, false);
    let blocker = root.join("History").join("history.json.tmp.new");
    std::fs::create_dir(&blocker).unwrap();

    let mut inserts = 0usize;
    assert!(service.recover_with(
        take_id,
        |_, _| panic!("saved voice reading should be used"),
        |_, original, words| {
            inserts += 1;
            assert_eq!(original, "שלום");
            assert!(words.to_lowercase().contains("one"));
            true
        },
    ));
    assert_eq!(inserts, 1);
    let corrected = service.last_dictation_text().unwrap();
    assert!(corrected.to_lowercase().contains("one"));

    let failed_write = rx.recv().unwrap();
    assert_eq!(
        service.write_landed_outcome(failed_write),
        super::super::LandedOutcome::ReplaceFailed(take_id)
    );
    assert_eq!(service.history.load()[0].text, "שלום");
    assert_eq!(service.hebrew_offer(), Some((take_id, true)));
    assert!(service.hebrew_history_pending(take_id));

    runner.show_hebrew_retry(take_id);
    assert_eq!(
        runner.block(),
        crate::take::Block::Hebrew {
            take: take_id,
            retry: true,
        }
    );

    // Retry while still blocked: neither recognition nor insertion runs again.
    assert!(service.recover_with(
        take_id,
        |_, _| panic!("retry must not recognize again"),
        |_, _, _| panic!("retry must not replace in the field again"),
    ));
    assert_eq!(
        service.write_landed_outcome(rx.recv().unwrap()),
        super::super::LandedOutcome::ReplaceFailed(take_id)
    );
    assert_eq!(service.hebrew_offer(), Some((take_id, true)));

    // Once History is writable, Runner's Try again completes the History update
    // without repeating recognition or insertion (no model and no receipt exist).
    std::fs::remove_dir(&blocker).unwrap();
    runner.hebrew_action(take_id, false);
    assert_eq!(runner.block(), crate::take::Block::Hidden);
    assert!(service.waiting().is_none());
    assert_eq!(
        service.write_landed_outcome(rx.recv().unwrap()),
        super::super::LandedOutcome::Replaced
    );
    assert!(service.hebrew_offer().is_none());
    assert_eq!(service.history.load()[0].text, corrected);

    // After restart (in-memory Last gone), Copy Last reads the corrected row.
    service.clear_last_dictation();
    assert_eq!(
        service.last_dictation_text().as_deref(),
        Some(corrected.as_str())
    );

    let _ = std::fs::remove_dir_all(&root);
}

/// Replay a public three-second take through the real key-down and key-up
/// path, including clipboard, focus checks and delivery into a disposable
/// entry. Only the microphone is substituted. Never print the field.
#[cfg(target_os = "linux")]
#[test]
#[ignore = "needs the private X11 entry, real models and a public Hebrew clip"]
fn automatic_take_in_an_isolated_field() {
    assert_eq!(std::env::var("RAMBLE_TEST_EMPTY_ENTRY").as_deref(), Ok("1"));
    let root = std::path::PathBuf::from(std::env::var_os("RAMBLE_HEBREW_TEST").unwrap());
    let sound = pcm(&root.join("he1.pcm"));
    assert_eq!(sound.len(), PREFIX);
    let mut service = Dictation::for_tests_in(
        root,
        Delivery {
            paste: inject::insert,
            ..delivery()
        },
    );
    service
        .preferences
        .update(|p| {
            p.hebrew = HebrewMode::Automatic;
            p.keep_dictations = Retention::Never;
        })
        .unwrap();
    load_voice(&service);
    let field = inject::target().unwrap();
    let check = |text: &str| {
        let start = Instant::now();
        while !inject::Receipt::test_field_has(&field, text) {
            assert!(start.elapsed() < Duration::from_secs(3));
            std::thread::sleep(Duration::from_millis(40));
        }
    };
    check("");
    service.stand_in = Some(super::super::StandIn {
        hears: Box::new(move || Capture::that_heard(&sound)),
        writes: Box::new(|_| panic!("the test must use the actual recognizer")),
    });
    service.begin(|| {}).unwrap();
    service.stand_in = None;
    let outcome = service.finish(Duration::from_secs(3), Some(field.clone()));
    assert!(matches!(outcome, super::super::Outcome::Inserted));
    let before = service.last_dictation_text().unwrap();
    assert!(before.chars().any(|c| ('א'..='ת').contains(&c)));
    check(&before);
    let (take, retry) = service.hebrew_offer().unwrap();
    assert!(!retry);
    assert!(service.not_hebrew(take));
    assert!(service.hebrew_paused());
    let after = service.last_dictation_text().unwrap();
    if before == after {
        assert_eq!(service.hebrew_offer(), Some((take, true)));
        eprintln!("field he1.pcm retry");
    } else {
        assert!(!after.trim().is_empty());
        assert!(service.hebrew_offer().is_none());
        eprintln!("field he1.pcm replaced");
    }
    check(&after);
    assert!(service.history.load().is_empty());
}
