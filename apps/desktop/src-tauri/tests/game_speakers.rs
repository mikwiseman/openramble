//! The loudspeaker of Reed aloud over ALSA, with its real loops and a real
//! stream. ALSA's own "null" stands in for the loudspeaker: it takes every
//! sample, and nobody hears it. So this runs without a sound card.
//!
//! One test in a program of its own, because ALSA's default is found through the
//! environment, which belongs to the whole program.
#![cfg(target_os = "linux")]

use openramble_desktop_lib::adapters::noise::{Noise, Speaker};
use ramble_game::Guest;
use std::time::{Duration, Instant};

fn until(what: &str, is_so: impl Fn() -> bool) {
    let began = Instant::now();
    while !is_so() {
        assert!(began.elapsed() < Duration::from_secs(120), "{what}");
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn the_guests_play_fall_silent_and_come_back() {
    let root = std::env::temp_dir().join(format!("ramble-game-alsa-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let alsa = root.join("alsa.conf");
    let there = "pcm.default { type null }\nctl.default { type null }\n";
    std::fs::write(&alsa, there).unwrap();
    std::env::set_var("ALSA_CONFIG_PATH", &alsa);
    std::env::set_var("PULSE_SERVER", format!("unix:{}/none", root.display()));

    let noise = Noise::open("ru");
    assert_eq!(noise.played(), -120.0);
    noise.volume(1.0, 0.0);
    noise.guests(&[(Guest::Radio, 1.0)], 0.0);
    until("the radio plays", || noise.played() > -40.0);
    until("and is drawn", || noise.loud(Guest::Radio) > 0.1);
    assert_eq!(noise.loud(Guest::Goose), 0.0);

    // The loops of all five come, also of the one who joins in last.
    noise.guests(&[(Guest::Goose, 1.0)], 0.0);
    until("the goose plays", || noise.loud(Guest::Goose) > 0.1);
    assert_eq!(noise.loud(Guest::Radio), 0.0);

    // A halt: silent, then closed, and open again when the person goes on.
    noise.volume(0.0, 0.3);
    until("it falls silent", || noise.played() <= -100.0);
    noise.suspend();
    assert_eq!(noise.played(), -120.0);
    noise.wake();
    noise.volume(1.0, 0.0);
    until("the goose is back", || noise.played() > -40.0);

    drop(noise);
    let _ = std::fs::remove_dir_all(&root);
}
