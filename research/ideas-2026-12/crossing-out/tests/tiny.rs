//! A whole net, small and of made-up numbers: `tiny.py` made it and asked
//! PyTorch, once, what it says.

use crossing_out::{BadFile, Tagger};

const TINY: &[u8] = include_bytes!("tiny.net");

fn assert_close(ours: &[f32], pytorch: &[f32]) {
    assert_eq!(ours.len(), pytorch.len());
    for (ours, pytorch) in ours.iter().zip(pytorch) {
        assert!((ours - pytorch).abs() < 1e-3, "{ours} and not {pytorch}");
    }
}

#[test]
fn says_what_pytorch_says() {
    let tagger = Tagger::new(TINY).unwrap();
    assert_close(
        &tagger.chances(&[
            "Send", "it", "to", "Anna", ",", "no", ",", "to", "Peter", ".",
        ]),
        &[
            0.96198, 0.96225, 0.96388, 0.96215, 0.95906, 0.58919, 0.36905, 0.91636, 0.39901,
            0.92339,
        ],
    );
    assert_close(&tagger.chances(&["Anna's", "no"]), &[0.97122, 0.97132]);
    assert_close(&tagger.chances(&[]), &[]);
}

#[test]
fn a_long_text_is_read_in_stretches_that_end_with_a_sentence() {
    let tagger = Tagger::new(TINY).unwrap();
    let first = ["Send", "it", "to", "Anna", "."];
    let second = [
        "No", ",", "to", "Peter", ",", "to", "Anna", ",", "to", "Peter",
    ];
    // The net has 16 places, two of them for the start and the end.
    let whole = tagger.chances(&[first.as_slice(), &second].concat());
    let parts = [tagger.chances(&first), tagger.chances(&second)].concat();
    assert_eq!(whole, parts);

    // Without a stop it is cut where it is full.
    let endless = ["it"; 40];
    assert_eq!(
        tagger.chances(&endless)[..14],
        tagger.chances(&endless[..14])
    );
    assert!(tagger.chances(&endless).iter().all(|&chance| chance > 0.0));
}

#[test]
fn a_text_that_takes_nothing_back_stays_whatever_the_net_says() {
    let tagger = Tagger::new(TINY).unwrap();
    let words = tagger.mark("Send it to Anna’s.");
    assert_eq!(words.len(), 5);
    assert_eq!(words[3].at, 11..19);
    assert!(words.iter().all(|word| !word.goes));
}

#[test]
fn a_broken_file_is_refused() {
    for length in 0..TINY.len() {
        assert_eq!(Tagger::new(&TINY[..length]).err(), Some(BadFile));
    }
    assert!(Tagger::new(&[TINY, &[0]].concat()).is_err());
    assert!(Tagger::new(&[b" ", TINY].concat()).is_err());
}
