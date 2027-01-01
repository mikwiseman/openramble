use super::*;
use crate::dictation::{tests::dictation_keeping_history_in, VoiceRoute};
use crate::session::Outcome;
use ramble_text::dictionary::DictionaryReplacement;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;

const RU: &str = "мы ждем маляра до утра";
const OTHER: &str = "мы ждем слесаря до утра";
const EN: &str = "we met the plumber at noon";
const SCRIBE: &str = "we met the doctor at noon";

fn timed(text: &str) -> Vec<TimedWordSpan> {
    text.split_whitespace()
        .enumerate()
        .map(|(i, word)| TimedWordSpan {
            text: word.into(),
            start_ms: i as i64 * 300,
            end_ms: (i + 1) as i64 * 300,
        })
        .collect()
}

fn question(text: &str, score: Box<Score>) -> Question {
    let pipeline = TextPipeline::default();
    Question {
        text: text.to_string(),
        language: desktop_language(text).unwrap(),
        samples: vec![0.1; WHOLE],
        words: timed(text),
        first: pipeline.run(text),
        pipeline,
        voice: Voice {
            certainty: vec![0.5; timed(text).len()],
            score,
        },
    }
}

#[test]
fn both_languages_ask_voice_before_the_pipeline_and_history() {
    for (first, second, language, route) in [
        (RU, OTHER, Language::Russian, VoiceRoute::Conditioned),
        (EN, SCRIBE, Language::English, VoiceRoute::Conditioned),
        (RU, OTHER, Language::Russian, VoiceRoute::StrangerAlone),
        (EN, SCRIBE, Language::English, VoiceRoute::StrangerAlone),
    ] {
        let root = std::env::temp_dir().join(format!(
            "second-history-{}-{language:?}",
            std::process::id()
        ));
        let service = dictation_keeping_history_in(root.join("History"), &root);
        let (reading, worker) = Reading::pair();
        let calls = Arc::<AtomicUsize>::default();
        let scores = Arc::clone(&calls);
        let check = Check {
            reading,
            voice: Voice {
                certainty: vec![0.5; timed(first).len()],
                score: Box::new(move |_, start, end| {
                    assert!(start >= 0 && end > start);
                    scores.fetch_add(1, Ordering::Relaxed);
                    Some(-1.0)
                }),
            },
        };
        let written = service.pipeline_for_current_prefs(None).process(second);
        let job = thread::spawn(move || {
            let request = worker.requests.recv().unwrap();
            assert_eq!(request.language, language);
            assert_eq!(request.text, first);
            assert_eq!(request.samples.len(), WHOLE);
            let result = request.decide(second, &worker.watch, true).unwrap();
            worker.reply.send(result).unwrap();
        });
        let result = service.process_and_deliver_recognized(
            first.into(),
            timed(first),
            NameCheck::Second(Box::new(check)),
            route,
            &vec![0.1; WHOLE],
            None,
            false,
            None,
            &mut None,
        );
        job.join().unwrap();
        assert_eq!(result, Outcome::Inserted);
        assert!(calls.load(Ordering::Relaxed) >= 2);
        assert_eq!(
            service.last_dictation_text().as_deref(),
            Some(written.text.as_str())
        );
        let rows = service.history().load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, written.text);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn only_a_confirmed_language_can_change_the_next_prediction() {
    let ears = SecondEars::default();
    ears.confirm(EN);
    ears.confirm("...");
    assert_eq!(ears.slot.lock().unwrap().last, Some(Language::English));
    ears.confirm(RU);
    assert_eq!(ears.slot.lock().unwrap().last, Some(Language::Russian));
    ears.rest();
    ears.confirm(EN);
    assert!(ears.slot.lock().unwrap().last.is_none());
}

#[test]
fn delete_all_forgets_remembered_language_and_taken_back_takes_do_not_ask_the_worker() {
    let root = std::env::temp_dir().join(format!(
        "second-delete-and-taken-back-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let service = dictation_keeping_history_in(root.join("History"), &root);

    // A confirmed language is remembered until Delete all clears it, without
    // cancelling an already-open recording's reader.
    service.second.confirm(EN);
    assert_eq!(
        service.second.slot.lock().unwrap().last,
        Some(Language::English)
    );
    let (live, active_worker) = Reading::pair();
    service.second.slot.lock().unwrap().current = Arc::downgrade(&live.watch);

    service.delete_all().unwrap();
    assert_eq!(
        service.second.slot.lock().unwrap().last,
        None,
        "Delete all must forget the last dictation language"
    );
    assert!(
        !active_worker.watch.stopped(),
        "Delete all must leave an open take's reader alone"
    );
    drop(live);

    // A taken-back dictation leaves no words to respell, so it must not ask
    // the second-ear worker or replace the remembered language.
    service.second.confirm(RU);
    let taken_back = "we met the plumber at noon. Scratch that.";
    let (reading, worker) = Reading::pair();
    let check = Check {
        reading,
        voice: Voice {
            certainty: vec![0.5; timed(taken_back).len()],
            score: Box::new(|_, _, _| panic!("taken-back take must not score spans")),
        },
    };
    {
        let mut machine = service.writing();
        machine.handle(ramble_core::session::Event::Pressed, true);
        machine.handle(ramble_core::session::Event::CaptureStarted, true);
        machine.handle(
            ramble_core::session::Event::Released {
                held: Duration::from_secs(2),
            },
            true,
        );
        machine.handle(
            ramble_core::session::Event::CaptureFinished {
                recorded: Duration::from_secs(2),
                truncated: false,
            },
            true,
        );
    }
    let result = service.process_and_deliver_recognized(
        taken_back.into(),
        timed(taken_back),
        NameCheck::Second(Box::new(check)),
        VoiceRoute::Conditioned,
        &vec![0.1; WHOLE],
        None,
        false,
        None,
        &mut None,
    );
    assert_eq!(result, Outcome::TakenBack);
    assert!(worker.watch.stopped());
    assert!(worker.requests.try_recv().is_err());
    assert_eq!(
        service.second.slot.lock().unwrap().last,
        Some(Language::Russian)
    );
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn a_stranger_an_unscorable_place_and_a_certain_word_never_win() {
    let watch = SecondWatch::default();
    for (first, other, stranger) in [(RU, OTHER, "слесаря"), (EN, SCRIBE, "doctor")] {
        let mut q = question(
            first,
            Box::new(move |text, _, _| {
                Some(if text.to_lowercase().contains(stranger) {
                    -30.
                } else {
                    -1.
                })
            }),
        );
        assert!(q.decide(other, &watch, true).is_none());
        q.voice.score = Box::new(|_, _, _| None);
        assert!(q.decide(other, &watch, false).is_none());
        q.voice.score = Box::new(|_, _, _| Some(-1.));
        q.voice.certainty.fill(0.98);
        assert!(q.decide(other, &watch, false).is_none());
        q.voice.certainty.fill(0.5);
        assert!(q.decide("", &watch, true).is_none());
        assert!(q
            .decide(if first == RU { SCRIBE } else { OTHER }, &watch, true)
            .is_none());
        assert!(q.decide(other, &watch, true).is_some());
        q.words[0].text = "displaced".into();
        assert!(q.decide(other, &watch, true).is_none());
    }
}

#[test]
fn taught_words_and_commands_stay_even_if_both_models_vote_for_a_change() {
    let watch = SecondWatch::default();
    let mut q = question(RU, Box::new(|_, _, _| Some(0.0)));
    q.pipeline
        .replacements
        .push(DictionaryReplacement::new("one", "маляра", "маляра"));
    q.first = q.pipeline.run(RU);
    assert!(q.decide(OTHER, &watch, true).is_none());
    for (said, heard) in [
        ("мы идем туда новая страка", "мы идем туда новая строка"),
        (
            "Take the bus. Scratch, uh, hat. Take the train.",
            "Take the bus. Scratch, uh, that. Take the train.",
        ),
        ("we met the doctor at noon", "we met at noon"),
    ] {
        let q = question(said, Box::new(|_, _, _| Some(0.0)));
        assert!(q.decide(heard, &watch, true).is_none());
    }
}

#[test]
fn held_for_voice_review_and_truncated_takes_never_ask_the_worker() {
    for (route, truncated) in [(VoiceRoute::Review, false), (VoiceRoute::Conditioned, true)] {
        let root =
            std::env::temp_dir().join(format!("second-skip-{}-{truncated}", std::process::id()));
        let service = dictation_keeping_history_in(root.join("History"), &root);
        let (reading, worker) = Reading::pair();
        let check = Check {
            reading,
            voice: question(RU, Box::new(|_, _, _| panic!())).voice,
        };
        let result = service.process_and_deliver_recognized(
            RU.into(),
            timed(RU),
            NameCheck::Second(Box::new(check)),
            route,
            &vec![0.1; WHOLE],
            None,
            truncated,
            None,
            &mut None,
        );
        assert_eq!(
            result,
            if truncated {
                Outcome::Truncated
            } else {
                Outcome::VoiceLocked
            }
        );
        assert!(worker.watch.stopped());
        assert!(worker.requests.try_recv().is_err());
        assert_eq!(service.last_dictation_text().is_some(), truncated);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn a_stalled_reader_cannot_hold_delivery_or_answer_the_next_take() {
    let (reading, worker) = Reading::pair();
    let (release, stalled) = mpsc::channel();
    let job = thread::spawn(move || {
        let request = worker.requests.recv().unwrap();
        stalled.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(worker.watch.stopped());
        assert!(worker.reply.send(request.pipeline.process(OTHER)).is_err());
    });
    // The setup can include lazy initialization of the entire text pipeline.
    let request = question(RU, Box::new(|_, _, _| None));
    let start = Instant::now();
    assert!(reading
        .ask(request, start + Duration::from_millis(40))
        .is_none());
    assert!(start.elapsed() < Duration::from_millis(400));
    let (next, worker) = Reading::pair();
    release.send(()).unwrap();
    job.join().unwrap();
    assert!(next.reply.try_recv().is_err());
    assert!(!worker.watch.stopped());
    drop(worker);
    assert!(next
        .ask(
            question(EN, Box::new(|_, _, _| None)),
            Instant::now() + budget(WHOLE)
        )
        .is_none());
}

#[test]
fn escape_and_switch_off_stop_live_work_without_touching_a_queued_take() {
    let root = std::env::temp_dir().join(format!("second-cancel-{}", std::process::id()));
    let service = dictation_keeping_history_in(root.join("History"), &root);
    let (prior, earlier) = Reading::pair();
    let (now, active) = Reading::pair();
    *service.second.recording.lock().unwrap() = Some(now);
    service.cancel();
    assert!(active.watch.stopped());
    assert!(!earlier.watch.stopped());
    service.second.slot.lock().unwrap().current = Arc::downgrade(&prior.watch);
    service.rest_second();
    assert!(earlier.watch.stopped());
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn turning_off_wakes_a_worker_while_the_sender_is_still_held() {
    let ears = SecondEars::default();
    let (held, worker) = Reading::pair();
    ears.slot.lock().unwrap().current = Arc::downgrade(&held.watch);
    let (started, waiting) = mpsc::channel();
    let job = thread::spawn(move || {
        assert!(worker.until_release(|| started.send(()).ok()).is_none());
    });
    waiting.recv_timeout(Duration::from_secs(2)).unwrap();
    ears.rest();
    assert!(matches!(
        held.reply.recv_timeout(Duration::from_secs(2)),
        Err(mpsc::RecvTimeoutError::Disconnected)
    ));
    job.join().unwrap();
}

#[test]
fn the_wait_is_one_budget_and_never_armed_during_speech() {
    for (seconds, ms) in [(2, 780), (5, 900), (10, 1100), (20, 1500), (30, 1900)] {
        assert_eq!(budget(seconds * RATE), Duration::from_millis(ms));
    }
    assert_eq!(budget(RATE / 2), Duration::from_millis(720));
    assert!(!live_on(2) && !live_on(3) && live_on(4) && live_on(8));
    let (reading, worker) = Reading::pair();
    assert!(!worker.watch.stopped());
    let check = Check {
        reading,
        voice: question(EN, Box::new(|_, _, _| None)).voice,
    };
    let pipeline = TextPipeline::default();
    assert!(check
        .corrected(
            EN,
            &vec![0.; LONGEST + 1],
            &timed(EN),
            &pipeline,
            &pipeline.run(EN),
            None,
        )
        .is_none());
    assert!(worker.requests.try_recv().is_err());
}

#[test]
fn with_no_spare_cores_or_a_different_language_skip_the_wait() {
    for language in [Language::Russian, Language::English] {
        let (mut reading, worker) = Reading::pair();
        reading.only = Some(language);
        reading.live = false;
        let mut q = question(RU, Box::new(|_, _, _| None));
        if language == Language::Russian {
            q.samples.push(0.);
        }
        assert!(reading.ask(q, Instant::now() + budget(WHOLE)).is_none());
        assert!(worker.requests.try_recv().is_err());
        assert!(worker.watch.stopped());
    }
}

/// Uses only a supplied model and the repository's public speech sample.
/// The recording is in English. This checks execution and ownership only.
#[test]
#[ignore = "set OPENRAMBLE_TEST_EAR_ROOT to a private fixture folder containing SecondEar/"]
fn a_real_ear_follows_capture_and_rejects_a_different_tail() {
    let root = std::path::PathBuf::from(std::env::var_os("OPENRAMBLE_TEST_EAR_ROOT").unwrap());
    let found = models::find(&root, Language::Russian).unwrap();
    let wav = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../web/ramble/tests/inaugural.wav");
    let (samples, rate) = ramble_audio::read_wav(&wav).unwrap();
    assert_eq!(rate, RATE as u32);
    let sound = &samples[..WHOLE];
    let mut cache = None;
    let mut language = Language::Russian;
    let watch = SecondWatch::default();
    assert!(Opened::get(&mut cache, &found, &watch).is_some());
    for same in [false, true] {
        let capture = Capture::that_heard(sound);
        let mut follow = capture.follow();
        let (reading, worker) = Reading::pair();
        let mut q = question(RU, Box::new(|_, _, _| None));
        q.samples = sound.to_vec();
        if !same {
            q.samples[100] += 0.1;
        }
        let mut ending = Some(q);
        let release = || {
            // The first second is live. Key-up supplies the second.
            let prefix = follow();
            assert_eq!(prefix.len(), RATE);
            reading.send.send(ending.take().unwrap()).unwrap();
            prefix
        };
        let heard = worker.read(
            &mut cache,
            &found,
            &root,
            Some((rate, release)),
            &mut language,
        );
        if same {
            let (_, answer, live) = heard.unwrap();
            assert!(live && !answer.trim().is_empty());
        } else {
            assert!(heard.is_none());
        }
        assert_eq!(capture.finish().0, sound);
    }

    let ears = SecondEars::default();
    ears.slot.lock().unwrap().cached = cache;
    let capture = Capture::that_heard(sound);
    let active = ears.start(&root, &capture, THREADS).unwrap();
    assert!(ears.start(&root, &capture, THREADS).is_none());
    ears.rest();
    assert!(active.watch.stopped());
    assert!(ears.start(&root, &capture, THREADS).is_none());
    drop(active);
    let until = Instant::now() + Duration::from_secs(5);
    while ears.slot.lock().unwrap().current.upgrade().is_some() {
        assert!(Instant::now() < until);
        thread::sleep(Duration::from_millis(10));
    }
    assert!(ears.slot.lock().unwrap().cached.is_none());
}
