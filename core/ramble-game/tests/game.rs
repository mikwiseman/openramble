//! End-to-end and fuzz tests for [`Game`], driven by a made-up room and reader.

use ramble_game::game::BEATEN;
use ramble_game::rules::{self, together};
use ramble_game::{Beaten, Effect, Event, Game, Guest, Hint, Scene, Verdict, View, STORIES_EN};
use serde_json::Value;

const FULL: f64 = -17.0;

fn first_story_pages() -> Vec<String> {
    let stories: Value = serde_json::from_str(STORIES_EN).unwrap();
    stories[0]["pages"]
        .as_array()
        .unwrap()
        .iter()
        .map(|page| page.as_str().unwrap().to_string())
        .collect()
}

/// A made-up room that turns `Game`'s effects into microphone levels while
/// checking the `Begin` / `Keep` / `Drop` and monotonic `lines` invariants on
/// every single step.
struct Room {
    game: Game,
    room_db: f64,
    /// `None` when loudspeakers are off or headphones are worn.
    coupling_db: Option<f64>,
    volume: f64,
    guests: Vec<(Guest, f64)>,
    open_page: Option<usize>,
    kept_pages: Vec<usize>,
    dropped_pages: Vec<usize>,
    lines_len: usize,
}

impl Room {
    fn new(pages: Vec<String>, alike: Vec<(String, String)>) -> Room {
        Room {
            game: Game::new(pages, alike),
            room_db: -62.0,
            coupling_db: Some(-8.0),
            volume: 0.0,
            guests: Vec::new(),
            open_page: None,
            kept_pages: Vec::new(),
            dropped_pages: Vec::new(),
            lines_len: 0,
        }
    }

    fn step(&mut self, event: Event) -> Vec<Effect> {
        let effects = self.game.step(event);
        for effect in &effects {
            match effect {
                Effect::Guests { shares, .. } => {
                    self.guests = shares.clone();
                }
                Effect::Volume { volume, .. } => {
                    self.volume = *volume;
                }
                Effect::Begin { page } => {
                    assert!(
                        self.open_page.is_none(),
                        "Begin({page}) while page {:?} is still open",
                        self.open_page
                    );
                    self.open_page = Some(*page);
                }
                Effect::Keep { page } => {
                    assert_eq!(
                        self.open_page,
                        Some(*page),
                        "Keep({page}) without matching Begin"
                    );
                    self.open_page = None;
                    self.kept_pages.push(*page);
                }
                Effect::Drop { page } => {
                    assert_eq!(
                        self.open_page,
                        Some(*page),
                        "Drop({page}) without matching Begin"
                    );
                    self.open_page = None;
                    self.dropped_pages.push(*page);
                }
            }
        }
        let view = self.game.view();
        assert!(
            view.lines.len() >= self.lines_len,
            "lines shrank from {} to {}",
            self.lines_len,
            view.lines.len()
        );
        self.lines_len = view.lines.len();
        effects
    }

    fn played_db(&self) -> f64 {
        if self.guests.is_empty() || self.volume <= 0.0 {
            -120.0
        } else {
            FULL + 20.0 * self.volume.log10()
        }
    }

    fn ambient_db(&self) -> f64 {
        let played = self.played_db();
        match self.coupling_db {
            Some(way) if played > -119.0 => together(&[played + way, self.room_db]),
            _ => self.room_db,
        }
    }

    /// Sends one silent frame (room + whatever arrives from the loudspeakers).
    fn tick_silent(&mut self) -> Vec<Effect> {
        let played = self.played_db();
        let level = self.ambient_db();
        self.step(Event::Frame {
            level,
            clipped: 0.0,
            played,
        })
    }

    /// Sends one spoken frame, raising the voice gently against noise as people do.
    fn tick_voice(&mut self, clipped: f64) -> Vec<Effect> {
        let played = self.played_db();
        let ambient = self.ambient_db();
        let voice_db = -30.0 + 2.0 * self.guests.len() as f64;
        let level = together(&[ambient, voice_db]);
        self.step(Event::Frame {
            level,
            clipped,
            played,
        })
    }

    fn ticks_silent(&mut self, count: usize) -> Vec<Effect> {
        let mut all = Vec::new();
        for _ in 0..count {
            all.extend(self.tick_silent());
        }
        all
    }

    /// Advances silent frames until `pred` holds on the current view, returning
    /// the number of frames spent and all emitted effects.
    fn wait_until<F>(&mut self, limit: usize, mut pred: F) -> (usize, Vec<Effect>)
    where
        F: FnMut(&View) -> bool,
    {
        let mut all = Vec::new();
        for n in 0..limit {
            if pred(&self.game.view()) {
                return (n, all);
            }
            all.extend(self.tick_silent());
        }
        assert!(
            pred(&self.game.view()),
            "view never matched after {limit} frames; now {:?}",
            self.game.view()
        );
        (limit, all)
    }

    /// Speaks for `spoken_frames`, then stays quiet until the page leaves `Scene::Page`
    /// or `Drop` is emitted.
    fn speak_and_pause(&mut self, spoken_frames: usize) -> Vec<Effect> {
        let mut all = Vec::new();
        for _ in 0..spoken_frames {
            all.extend(self.tick_voice(0.0));
            if self.game.view().scene != Scene::Page {
                return all;
            }
        }
        for _ in 0..80 {
            let eff = self.tick_silent();
            let left_take = eff
                .iter()
                .any(|e| matches!(e, Effect::Keep { .. } | Effect::Drop { .. }));
            all.extend(eff);
            if left_take || self.game.view().scene != Scene::Page {
                return all;
            }
        }
        panic!(
            "page stayed open after speaking {spoken_frames} frames; view = {:?}",
            self.game.view()
        );
    }
}

#[test]
fn whole_story_runs_all_twelve_pages_and_beats_all_guests() {
    let pages = first_story_pages();
    assert_eq!(pages.len(), 12);
    let mut room = Room::new(pages.clone(), vec![("steven".into(), "stephen".into())]);

    assert_eq!(room.game.view().scene, Scene::Room);
    // 0.4 s settle (8) + 1.7 s hear (34) = 42 frames.
    let (room_frames, room_effects) = room.wait_until(60, |v| v.scene == Scene::Page);
    assert_eq!(room_frames, 42);
    assert!(room_effects.contains(&Effect::Begin { page: 0 }));

    let mut seen_comes = Vec::new();
    for (idx, page_text) in pages.iter().enumerate() {
        if let Scene::Comes { guest, beaten } = room.game.view().scene {
            seen_comes.push((idx, guest, beaten));
            let (_, comes_effects) = room.wait_until(200, |v| v.scene == Scene::Page);
            assert!(comes_effects.contains(&Effect::Begin { page: idx }));
        }
        assert_eq!(room.game.view().scene, Scene::Page);
        assert_eq!(room.game.view().page, idx);

        let spoken = (page_text.chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
        let read_effects = room.speak_and_pause(spoken);
        assert!(read_effects.contains(&Effect::Keep { page: idx }));
        assert_eq!(
            room.game.view().scene,
            Scene::Done {
                verdict: Verdict::Through
            }
        );

        // Ramble writes the page quickly (after 3 frames = 0.15 s).
        room.ticks_silent(3);
        assert_eq!(
            room.game.view().scene,
            Scene::Done {
                verdict: Verdict::Through
            }
        );
        let written_text = page_text.replace("Steven", "Stephen");
        let w_eff = room.step(Event::Written {
            page: idx,
            words: Some(written_text),
        });
        assert!(w_eff.is_empty(), "Done waits until 0.75 s");

        // Remaining 11 frames stay in Done; the 12th (total 15 = 0.75 s) moves on.
        room.ticks_silent(11);
        assert_eq!(
            room.game.view().scene,
            Scene::Done {
                verdict: Verdict::Through
            }
        );
        let exit_eff = room.tick_silent();
        if idx + 1 == pages.len() {
            assert_eq!(room.game.view().scene, Scene::Over);
            assert!(exit_eff.contains(&Effect::Volume {
                volume: 0.0,
                seconds: 1.2
            }));
        } else {
            assert_ne!(
                room.game.view().scene,
                Scene::Done {
                    verdict: Verdict::Through
                }
            );
        }
    }

    assert_eq!(
        seen_comes,
        vec![
            (2, Guest::Radio, Some(Beaten::Quiet)),
            (4, Guest::Cafe, Some(Beaten::Guest(Guest::Radio))),
            (6, Guest::Neighbours, Some(Beaten::Guest(Guest::Cafe))),
            (8, Guest::Band, Some(Beaten::Guest(Guest::Neighbours))),
            (10, Guest::Goose, Some(Beaten::Guest(Guest::Band))),
        ]
    );

    let view = room.game.view();
    assert_eq!(view.scene, Scene::Over);
    assert!(!view.is_noisy);
    assert_eq!(view.lines.len(), 12);
    for line in &view.lines {
        assert_eq!(line.verdict, Verdict::Through);
        assert!((line.height - 1.0).abs() < 1e-9);
        assert!(line.understood.as_ref().unwrap().iter().all(|&ok| ok));
    }

    let outcome = room.game.outcome();
    assert_eq!(outcome.unwritten, 0);
    assert!(outcome.words > 100);
    assert_eq!(outcome.understood, outcome.words);
    assert_eq!(outcome.beaten, Guest::ALL.to_vec());
    for guest in Guest::ALL {
        assert!(room.game.is_guest_beaten(guest));
    }
}

#[test]
fn page_read_half_then_whole_retries_once_and_nudge_clears() {
    let pages = first_story_pages();
    let mut room = Room::new(pages[..2].to_vec(), vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    // Silence past NUDGE (5 s = 100 frames) shows Hint::Nudge.
    room.ticks_silent(102);
    assert_eq!(room.game.view().hint, Some(Hint::Nudge));

    // Speak for 1.5 s (30 frames) — enough to pass 0.4 s, less than 60% of the page.
    let eff = room.speak_and_pause(30);
    assert!(eff.contains(&Effect::Drop { page: 0 }));
    assert!(room.game.view().lines.is_empty());

    // 3 frames (0.15 s) later, page 0 begins again with Hint::HeardLittle.
    room.ticks_silent(2);
    assert!(room.open_page.is_none());
    let retry_eff = room.tick_silent();
    assert!(retry_eff.contains(&Effect::Begin { page: 0 }));
    assert_eq!(room.game.view().hint, Some(Hint::HeardLittle));

    // Voice clears the retry hint.
    room.tick_voice(0.0);
    assert_eq!(room.game.view().hint, None);

    // Finish reading page 0 whole.
    let full = (pages[0].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    let keep_eff = room.speak_and_pause(full);
    assert!(keep_eff.contains(&Effect::Keep { page: 0 }));
    assert_eq!(
        room.game.view().scene,
        Scene::Done {
            verdict: Verdict::Through
        }
    );
    assert_eq!(room.game.view().lines.len(), 1);
    assert_eq!(room.game.view().lines[0].verdict, Verdict::Through);
}

#[test]
fn page_lost_twice_is_kept_and_moves_on() {
    let pages = first_story_pages();
    let mut room = Room::new(pages[..4].to_vec(), vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    // Quiet page 0: lost once -> dropped & retried; lost twice -> kept as Lost.
    let first = room.speak_and_pause(20);
    assert!(first.contains(&Effect::Drop { page: 0 }));
    room.ticks_silent(3);
    assert_eq!(room.game.view().hint, Some(Hint::HeardLittle));

    let second = room.speak_and_pause(20);
    assert!(second.contains(&Effect::Keep { page: 0 }));
    assert_eq!(
        room.game.view().scene,
        Scene::Done {
            verdict: Verdict::Lost
        }
    );
    assert_eq!(room.game.view().lines.len(), 1);
    assert_eq!(room.game.view().lines[0].verdict, Verdict::Lost);

    // Wait out Done (1.5 s without Written) -> page 1 opens.
    let (done_frames, _) = room.wait_until(40, |v| v.scene == Scene::Page);
    assert_eq!(done_frames, 30);
    assert_eq!(room.game.view().page, 1);

    // Read page 1 whole so Radio joins for page 2.
    let full1 = (pages[1].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    room.speak_and_pause(full1);
    room.wait_until(200, |v| v.scene == Scene::Page && v.page == 2);

    // Noisy page 2 lost once -> Hint::LostTo(Guest::Radio); lost twice -> kept as Lost.
    let noisy_first = room.speak_and_pause(20);
    assert!(noisy_first.contains(&Effect::Drop { page: 2 }));
    room.ticks_silent(3);
    assert_eq!(room.game.view().hint, Some(Hint::LostTo(Guest::Radio)));

    let noisy_second = room.speak_and_pause(20);
    assert!(noisy_second.contains(&Effect::Keep { page: 2 }));
    assert_eq!(room.game.view().lines[2].verdict, Verdict::Lost);
}

#[test]
fn again_three_times_preserves_second_try() {
    let pages = first_story_pages();
    let mut room = Room::new(pages[..2].to_vec(), vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    for _ in 0..3 {
        room.ticks_silent(5);
        let eff = room.step(Event::Again);
        assert_eq!(eff, vec![Effect::Drop { page: 0 }]);
        // Pressing Again again during the 0.15 s retry pause does nothing.
        assert!(room.step(Event::Again).is_empty());
        room.ticks_silent(2);
        let begin = room.tick_silent();
        assert_eq!(begin, vec![Effect::Begin { page: 0 }]);
        assert_eq!(room.game.view().hint, None);
    }

    // Still gets a second try after losing once.
    let lost = room.speak_and_pause(20);
    assert!(lost.contains(&Effect::Drop { page: 0 }));
    room.ticks_silent(3);
    assert_eq!(room.game.view().hint, Some(Hint::HeardLittle));

    let full = (pages[0].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    let kept = room.speak_and_pause(full);
    assert!(kept.contains(&Effect::Keep { page: 0 }));
    assert_eq!(room.game.view().lines[0].verdict, Verdict::Through);
}

#[test]
fn loudspeaker_off_then_on_in_comes_and_mid_page() {
    let pages = first_story_pages();
    let mut room = Room::new(pages[..4].to_vec(), vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    // Read quiet pages 0 and 1 cleanly.
    for (idx, page_text) in pages.iter().enumerate().take(2) {
        let full = (page_text.chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
        room.speak_and_pause(full);
        room.step(Event::Written {
            page: idx,
            words: Some(page_text.clone()),
        });
        if idx == 0 {
            room.wait_until(30, |v| v.scene == Scene::Page);
        }
    }

    // Turn loudspeaker off before Radio enters.
    room.coupling_db = None;
    room.wait_until(30, |v| {
        matches!(
            v.scene,
            Scene::Comes {
                guest: Guest::Radio,
                ..
            }
        )
    });

    // Radio ramps to full volume and notices nothing arrives -> Missing.
    room.wait_until(200, |v| {
        v.scene
            == Scene::Missing {
                guest: Guest::Radio,
            }
    });
    assert!((room.volume - 1.0).abs() < 1e-9);

    // Turn loudspeaker back on -> returns to Comes, finishes tuning, opens page 2.
    room.coupling_db = Some(-8.0);
    room.wait_until(30, |v| {
        matches!(
            v.scene,
            Scene::Comes {
                guest: Guest::Radio,
                beaten: None
            }
        )
    });
    room.wait_until(200, |v| v.scene == Scene::Page);
    assert_eq!(room.game.view().page, 2);
    assert!(room.game.view().is_noisy);

    // Speak briefly, then turn loudspeaker off mid-page -> gone -> Drop + Missing.
    for _ in 0..10 {
        room.tick_voice(0.0);
    }
    room.coupling_db = None;
    let (_, gone_eff) = room.wait_until(80, |v| {
        v.scene
            == Scene::Missing {
                guest: Guest::Radio,
            }
    });
    assert!(gone_eff.contains(&Effect::Drop { page: 2 }));

    // Turn loudspeaker back on -> re-tunes in Comes -> opens page 2 again.
    room.coupling_db = Some(-8.0);
    room.wait_until(200, |v| v.scene == Scene::Page);
    assert_eq!(room.game.view().page, 2);

    let full2 = (pages[2].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    let keep = room.speak_and_pause(full2);
    assert!(keep.contains(&Effect::Keep { page: 2 }));
    assert_eq!(room.game.view().lines[2].guests, vec![Guest::Radio]);
}

#[test]
fn alone_finishes_without_noise_and_beats_no_skipped_guests() {
    let pages = first_story_pages();
    let mut room = Room::new(pages[..6].to_vec(), vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    for (idx, page_text) in pages.iter().enumerate().take(2) {
        let full = (page_text.chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
        room.speak_and_pause(full);
        room.step(Event::Written {
            page: idx,
            words: Some(page_text.clone()),
        });
        if idx == 0 {
            room.wait_until(30, |v| v.scene == Scene::Page);
        }
    }

    // Speaker off -> Missing(Radio) -> choose Alone.
    room.coupling_db = None;
    room.wait_until(200, |v| {
        v.scene
            == Scene::Missing {
                guest: Guest::Radio,
            }
    });
    let alone_eff = room.step(Event::Alone);
    assert!(alone_eff.contains(&Effect::Volume {
        volume: 0.0,
        seconds: 0.15
    }));
    assert!(alone_eff.contains(&Effect::Guests {
        shares: vec![],
        seconds: 0.15
    }));
    assert!(alone_eff.contains(&Effect::Begin { page: 2 }));
    assert_eq!(room.game.view().scene, Scene::Page);
    assert!(!room.game.view().is_noisy);

    // Remaining pages (2..6) run in quiet without ever entering Comes or Missing.
    for (idx, page_text) in pages.iter().enumerate().take(6).skip(2) {
        assert_eq!(room.game.view().scene, Scene::Page);
        assert!(!room.game.view().is_noisy);
        let full = (page_text.chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
        room.speak_and_pause(full);
        room.step(Event::Written {
            page: idx,
            words: Some(page_text.clone()),
        });
        room.ticks_silent(15);
    }

    assert_eq!(room.game.view().scene, Scene::Over);
    assert!(room.game.outcome().beaten.is_empty());
    assert!(!room.game.is_guest_beaten(Guest::Radio));
    assert!(!room.game.is_guest_beaten(Guest::Cafe));
}

#[test]
fn halt_and_resume_in_every_scene() {
    let pages = first_story_pages();
    let mut room = Room::new(pages[..4].to_vec(), vec![]);

    // 1. Halt in Room -> Resume restarts Room.
    room.ticks_silent(10);
    assert_eq!(room.game.view().scene, Scene::Room);
    let eff = room.step(Event::Halt);
    assert_eq!(
        eff,
        vec![Effect::Volume {
            volume: 0.0,
            seconds: 0.3
        }]
    );
    assert_eq!(room.game.view().scene, Scene::Paused);
    assert!(room.step(Event::Resume).is_empty());
    assert_eq!(room.game.view().scene, Scene::Room);
    let (frames, _) = room.wait_until(60, |v| v.scene == Scene::Page);
    assert_eq!(frames, 42);

    // 2. Halt in Page 0 (no page read yet) -> Drop + Volume 0; Resume runs Room again.
    room.tick_voice(0.0);
    let eff = room.step(Event::Halt);
    assert!(eff.contains(&Effect::Volume {
        volume: 0.0,
        seconds: 0.3
    }));
    assert!(eff.contains(&Effect::Drop { page: 0 }));
    assert_eq!(room.game.view().scene, Scene::Paused);
    room.step(Event::Resume);
    assert_eq!(room.game.view().scene, Scene::Room);
    room.wait_until(60, |v| v.scene == Scene::Page);

    // 3. Halt in Done of page 0 -> no Drop, page 0 stays kept; Resume goes straight to page 1.
    let full0 = (pages[0].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    room.speak_and_pause(full0);
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));
    let eff = room.step(Event::Halt);
    assert_eq!(
        eff,
        vec![Effect::Volume {
            volume: 0.0,
            seconds: 0.3
        }]
    );
    assert_eq!(room.game.view().lines.len(), 1);
    let resume_eff = room.step(Event::Resume);
    assert_eq!(resume_eff, vec![Effect::Begin { page: 1 }]);
    assert_eq!(room.game.view().scene, Scene::Page);
    assert_eq!(room.game.view().page, 1);

    // Finish page 1 so Radio comes for page 2.
    let full1 = (pages[1].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    room.speak_and_pause(full1);
    room.step(Event::Written {
        page: 1,
        words: Some(pages[1].clone()),
    });
    room.ticks_silent(15);
    assert!(matches!(
        room.game.view().scene,
        Scene::Comes {
            guest: Guest::Radio,
            ..
        }
    ));

    // 4. Halt in Comes -> Resume restarts Comes(Radio).
    let eff = room.step(Event::Halt);
    assert_eq!(
        eff,
        vec![Effect::Volume {
            volume: 0.0,
            seconds: 0.3
        }]
    );
    assert_eq!(room.game.view().scene, Scene::Paused);
    let resume_eff = room.step(Event::Resume);
    assert!(resume_eff
        .iter()
        .any(|e| matches!(e, Effect::Guests { shares, .. } if shares.len() == 1)));
    assert!(matches!(
        room.game.view().scene,
        Scene::Comes {
            guest: Guest::Radio,
            ..
        }
    ));

    // 5. Halt in Missing -> Resume restarts Comes(Radio).
    room.coupling_db = None;
    room.wait_until(200, |v| {
        v.scene
            == Scene::Missing {
                guest: Guest::Radio,
            }
    });
    let eff = room.step(Event::Halt);
    assert_eq!(
        eff,
        vec![Effect::Volume {
            volume: 0.0,
            seconds: 0.3
        }]
    );
    room.coupling_db = Some(-8.0);
    room.step(Event::Resume);
    assert!(matches!(
        room.game.view().scene,
        Scene::Comes {
            guest: Guest::Radio,
            ..
        }
    ));
    room.wait_until(200, |v| v.scene == Scene::Page);

    // Finish page 2 so we enter page 3 (Radio already there, comer(3) == None).
    let full2 = (pages[2].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    room.speak_and_pause(full2);
    room.step(Event::Written {
        page: 2,
        words: Some(pages[2].clone()),
    });
    room.ticks_silent(15);
    assert_eq!(room.game.view().scene, Scene::Page);
    assert_eq!(room.game.view().page, 3);

    // 6. Halt in Page 3 -> Drop + Volume 0; Resume re-tunes last guest (Radio) then page 3.
    let eff = room.step(Event::Halt);
    assert!(eff.contains(&Effect::Drop { page: 3 }));
    assert!(eff.contains(&Effect::Volume {
        volume: 0.0,
        seconds: 0.3
    }));
    room.step(Event::Resume);
    assert_eq!(
        room.game.view().scene,
        Scene::Comes {
            guest: Guest::Radio,
            beaten: None
        }
    );
    room.wait_until(200, |v| v.scene == Scene::Page);
    assert_eq!(room.game.view().page, 3);

    // 7. Halt in Done of the last page (page 3) -> Resume goes straight to Over.
    let full3 = (pages[3].chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 4;
    room.speak_and_pause(full3);
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));
    room.step(Event::Halt);
    assert_eq!(room.game.view().scene, Scene::Paused);
    let over_eff = room.step(Event::Resume);
    assert_eq!(room.game.view().scene, Scene::Over);
    assert!(over_eff.contains(&Effect::Volume {
        volume: 0.0,
        seconds: 1.2
    }));

    // 8. Halt in Over does nothing.
    assert!(room.step(Event::Halt).is_empty());
    assert_eq!(room.game.view().scene, Scene::Over);
}

#[test]
fn written_waiting_late_never_wrong_page_and_beaten_threshold() {
    // 4 pages of exact 6 words each so two-thirds math is crystal clear.
    let pages = vec![
        "one two three four five six".into(),
        "alpha beta gamma delta epsilon zeta".into(),
        "red orange yellow green blue violet".into(),
        "cat dog bird fish frog bear".into(),
    ];
    let mut room = Room::new(pages.clone(), vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    // Wrong pages before anything is kept do nothing.
    assert!(room
        .step(Event::Written {
            page: 0,
            words: Some(pages[0].clone())
        })
        .is_empty());
    assert!(room
        .step(Event::Written {
            page: 99,
            words: Some("anything".into())
        })
        .is_empty());

    // Page 0: Written arrives between 0.75 s and 1.5 s (at frame 20 = 1.0 s).
    room.speak_and_pause(45);
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));
    room.ticks_silent(20);
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));
    let eff = room.step(Event::Written {
        page: 0,
        words: Some("".into()),
    });
    // They can be seen for 0.6 s before the next page comes.
    assert!(eff.is_empty());
    room.ticks_silent(11);
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));
    let eff = room.tick_silent();
    assert!(eff.contains(&Effect::Begin { page: 1 }));
    assert_eq!(room.game.view().scene, Scene::Page);
    // 0 of 6 words understood -> height clamped to 0.12.
    assert!((room.game.view().lines[0].height - 0.12).abs() < 1e-9);
    assert_eq!(room.game.view().lines[0].understood, Some(vec![false; 6]));

    // Page 1: Written with None arrives at frame 5 -> Done finishes at frame 15 (0.75 s),
    // understood stays None, height stays loudness-based, unwritten counts it.
    room.speak_and_pause(45);
    let loudness_height = room.game.view().lines[1].height;
    room.ticks_silent(5);
    room.step(Event::Written {
        page: 1,
        words: None,
    });
    room.ticks_silent(9);
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));
    room.tick_silent();
    assert!(matches!(
        room.game.view().scene,
        Scene::Comes {
            guest: Guest::Radio,
            ..
        }
    ));
    assert_eq!(room.game.view().lines[1].understood, None);
    assert!((room.game.view().lines[1].height - loudness_height).abs() < 1e-9);
    assert_eq!(room.game.outcome().unwritten, 1);

    // Page 2 (Radio): never written during Done -> times out at 30 frames (1.5 s).
    room.wait_until(200, |v| v.scene == Scene::Page);
    room.speak_and_pause(45);
    let (waited, _) = room.wait_until(40, |v| v.scene == Scene::Page);
    assert_eq!(waited, 30);
    assert_eq!(room.game.view().page, 3);
    assert_eq!(room.game.view().lines[2].understood, None);

    // Page 3 (Radio): finish story without Written for page 2 or 3 yet.
    room.speak_and_pause(45);
    room.wait_until(40, |v| v.scene == Scene::Over);

    // Both Radio pages unwritten and Through -> beaten by loudness fallback!
    assert!(room.game.is_guest_beaten(Guest::Radio));
    assert_eq!(room.game.outcome().unwritten, 3);

    // Late Written after Over for page 2 (3 of 6 words) and page 3 (4 of 6 words):
    // 7 / 12 = 0.5833 < BEATEN (2/3) -> Radio is NO LONGER beaten!
    assert!(room
        .step(Event::Written {
            page: 2,
            words: Some("red orange yellow".into())
        })
        .is_empty());
    assert!(room
        .step(Event::Written {
            page: 3,
            words: Some("cat dog bird fish".into())
        })
        .is_empty());
    assert!((room.game.view().lines[2].height - 0.5).abs() < 1e-9);
    assert!((room.game.view().lines[3].height - (4.0 / 6.0)).abs() < 1e-9);
    assert!((BEATEN - 2.0 / 3.0).abs() < 1e-12);
    assert!(!room.game.is_guest_beaten(Guest::Radio));

    // Update page 2 to 4 of 6 words -> 8 / 12 = 2/3 >= BEATEN -> Radio IS beaten!
    room.step(Event::Written {
        page: 2,
        words: Some("red orange yellow green".into()),
    });
    assert!(room.game.is_guest_beaten(Guest::Radio));
    let outcome = room.game.outcome();
    assert_eq!(outcome.understood, 8);
    assert_eq!(outcome.words, 18); // pages 0, 2, 3 written; page 1 unwritten
    assert_eq!(outcome.unwritten, 1);
    assert_eq!(outcome.beaten, vec![Guest::Radio]);
}

#[test]
fn clipping_and_silent_mic_give_trouble_hints_on_first_try() {
    let pages = vec!["one two three four five six seven eight".into()];
    let mut room = Room::new(pages, vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    // Silent microphone + Next -> Hint::Silent on first try.
    room.step(Event::Frame {
        level: -120.0,
        clipped: 0.0,
        played: -120.0,
    });
    let eff = room.step(Event::Next);
    assert!(eff.contains(&Effect::Drop { page: 0 }));
    room.ticks_silent(3);
    assert_eq!(room.game.view().hint, Some(Hint::Silent));

    // Fresh game for TooClose (clipped > 0.001).
    let mut room2 = Room::new(
        vec!["one two three four five six seven eight".into()],
        vec![],
    );
    room2.wait_until(60, |v| v.scene == Scene::Page);
    for _ in 0..45 {
        room2.tick_voice(0.01);
    }
    let eff2 = room2.step(Event::Next);
    assert!(eff2.contains(&Effect::Drop { page: 0 }));
    room2.ticks_silent(3);
    assert_eq!(room2.game.view().hint, Some(Hint::TooClose));
}

#[test]
fn late_played_window_counts_last_nine_frames() {
    let pages = vec![
        "one two three four five six".into(),
        "alpha beta gamma delta epsilon zeta".into(),
        "red orange yellow green blue violet".into(),
    ];
    let mut room = Room::new(pages, vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    for idx in 0..2 {
        room.speak_and_pause(45);
        room.wait_until(40, |v| {
            v.scene
                != Scene::Done {
                    verdict: Verdict::Through,
                }
        });
        if idx == 0 {
            assert_eq!(room.game.view().scene, Scene::Page);
        }
    }
    room.wait_until(200, |v| v.scene == Scene::Page);
    assert_eq!(room.game.view().page, 2);

    // Loudspeaker played loudly (-25 dB) one frame ago, then goes quiet (-80 dB),
    // while the microphone still hears the delayed echo (-33 dB, with way ~ -8 dB)
    // for 8 frames. Because LATE = 9, expected noise stays at ~-33 dB so zero
    // speech is falsely counted.
    room.step(Event::Frame {
        level: -33.0,
        clipped: 0.0,
        played: -25.0,
    });
    for _ in 0..8 {
        room.step(Event::Frame {
            level: -33.0,
            clipped: 0.0,
            played: -80.0,
        });
    }
    assert_eq!(room.game.view().wind, 0.0);
    assert_eq!(room.game.view().inked, 0);

    // On the 9th quiet-played frame (10th overall), -25 dB has left the 9-frame
    // window, so -33 dB now stands well above expected noise and registers as voice.
    room.step(Event::Frame {
        level: -33.0,
        clipped: 0.0,
        played: -80.0,
    });
    assert!(room.game.view().wind > 0.0);
}

#[test]
fn written_while_paused_and_out_of_order_during_done() {
    let pages = vec![
        "one two three four five six".into(),
        "alpha beta gamma delta epsilon zeta".into(),
        "red orange yellow green blue violet".into(),
    ];
    let mut room = Room::new(pages.clone(), vec![]);
    room.wait_until(60, |v| v.scene == Scene::Page);

    // Finish page 0 without Written -> Done times out at 30 frames -> Page 1.
    room.speak_and_pause(45);
    room.wait_until(40, |v| v.scene == Scene::Page);
    assert_eq!(room.game.view().page, 1);

    // Finish page 1 -> Done(page 1).
    room.speak_and_pause(45);
    room.ticks_silent(20);
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));

    // Late Written for page 0 arrives during Done(page 1): updates page 0,
    // does NOT end Done(page 1) early!
    let eff = room.step(Event::Written {
        page: 0,
        words: Some("one two three".into()),
    });
    assert!(eff.is_empty());
    assert!(matches!(room.game.view().scene, Scene::Done { .. }));
    assert!((room.game.view().lines[0].height - 0.5).abs() < 1e-9);

    // Halt during Done(page 1), then Written for page 1 arrives while Paused.
    room.step(Event::Halt);
    assert_eq!(room.game.view().scene, Scene::Paused);
    assert!(room
        .step(Event::Written {
            page: 1,
            words: Some(pages[1].clone())
        })
        .is_empty());
    assert!((room.game.view().lines[1].height - 1.0).abs() < 1e-9);
    assert_eq!(room.game.outcome().unwritten, 0);
}

#[test]
fn quiet_loudspeaker_shows_louder_hint_and_alone_mid_page() {
    let pages = vec![
        "one two three four five six".into(),
        "alpha beta gamma delta epsilon zeta".into(),
        "red orange yellow green blue violet".into(),
    ];
    let mut room = Room::new(pages, vec![]);
    // Weak coupling so at volume < 1 it is below room+4, and at volume = 1 it is
    // audible (is_there) yet far too quiet for the target (!is_enough).
    room.coupling_db = Some(-43.0);
    room.wait_until(60, |v| v.scene == Scene::Page);

    for _ in 0..2 {
        room.speak_and_pause(45);
        room.wait_until(40, |v| !matches!(v.scene, Scene::Done { .. }));
    }
    assert!(matches!(
        room.game.view().scene,
        Scene::Comes {
            guest: Guest::Radio,
            ..
        }
    ));

    let mut saw_louder = false;
    let mut asked = 0;
    for _ in 0..400 {
        if room.game.view().hint == Some(Hint::Louder) {
            saw_louder = true;
            asked += 1;
        }
        if room.game.view().scene == Scene::Page {
            break;
        }
        room.tick_silent();
    }
    assert!(
        saw_louder,
        "expected Hint::Louder when speaker cannot reach target"
    );
    // It is asked for long enough to do it, and then the game goes on.
    assert!((160..260).contains(&asked), "asked for {asked} frames");
    assert_eq!(room.game.view().scene, Scene::Page);

    // Now test Alone after speaker dies mid-page: set strong coupling first on a fresh game.
    let mut room2 = Room::new(
        vec![
            "one two three four five six".into(),
            "alpha beta gamma delta epsilon zeta".into(),
            "red orange yellow green blue violet".into(),
        ],
        vec![],
    );
    room2.wait_until(60, |v| v.scene == Scene::Page);
    for _ in 0..2 {
        room2.speak_and_pause(45);
        room2.wait_until(40, |v| !matches!(v.scene, Scene::Done { .. }));
    }
    room2.wait_until(200, |v| v.scene == Scene::Page);
    assert_eq!(room2.game.view().page, 2);

    // Stay silent past NUDGE so Hint::NudgeLoud appears, then cut speaker mid-page ->
    // Missing -> Alone resumes page 2 quietly without leaking the stale nudge hint.
    room2.ticks_silent(102);
    assert_eq!(room2.game.view().hint, Some(Hint::NudgeLoud));
    room2.coupling_db = None;
    room2.wait_until(80, |v| {
        v.scene
            == Scene::Missing {
                guest: Guest::Radio,
            }
    });
    let eff = room2.step(Event::Alone);
    assert!(eff.contains(&Effect::Begin { page: 2 }));
    assert_eq!(room2.game.view().scene, Scene::Page);
    assert!(!room2.game.view().is_noisy);
    assert_eq!(room2.game.view().hint, None);
}

#[test]
fn hundred_thousand_random_events_preserve_all_invariants() {
    struct Rng(u64);
    impl Rng {
        fn next(&mut self) -> u64 {
            let mut x = self.0;
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            self.0 = x;
            x
        }
        fn range(&mut self, bound: u64) -> u64 {
            self.next() % bound
        }
        fn f64(&mut self, low: f64, high: f64) -> f64 {
            let unit = (self.next() >> 11) as f64 / ((1u64 << 53) as f64);
            low + unit * (high - low)
        }
    }

    let pages = first_story_pages();
    let mut rng = Rng(0x5EED_CAFE_1234_5678);

    // One single game with 100,000 random events, plus edge-case stories (empty, single empty page).
    for (story, count) in [
        (pages.clone(), 100_000usize),
        (vec![], 1_000),
        (vec!["".to_string()], 2_000),
    ] {
        let mut room = Room::new(story.clone(), vec![("steven".into(), "stephen".into())]);
        for _ in 0..count {
            let event = match rng.range(100) {
                0..=74 => Event::Frame {
                    level: rng.f64(-120.0, 0.0),
                    clipped: if rng.range(20) == 0 {
                        rng.f64(0.0, 0.05)
                    } else {
                        0.0
                    },
                    played: rng.f64(-120.0, -5.0),
                },
                75..=82 => {
                    let page = rng.range(16) as usize;
                    let words = match rng.range(4) {
                        0 => None,
                        1 => Some(String::new()),
                        2 if page < story.len() => Some(story[page].clone()),
                        _ => Some("the goose lift".into()),
                    };
                    Event::Written { page, words }
                }
                83..=86 => Event::Again,
                87..=90 => Event::Next,
                91..=93 => Event::Alone,
                94..=96 => Event::Halt,
                _ => Event::Resume,
            };
            room.step(event);

            let view = room.game.view();
            let outcome = room.game.outcome();
            assert!(outcome.understood <= outcome.words);
            assert!(outcome.unwritten <= view.lines.len());
            assert_eq!(view.of, story.len());
            assert!(rules::guests_at(view.page).len() <= Guest::ALL.len());
        }
    }
}
