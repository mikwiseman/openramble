//! A page is measured frame by frame, and its end finds the answer ready.

use ramble_game::loud::{measure, Levels};

#[test]
fn levels_kept_in_order_measure_like_the_whole_page() {
    let mut page: Vec<f64> = Vec::new();
    let mut levels = Levels::default();
    assert!(levels.is_empty());
    assert_eq!(levels.measure(), measure(&page));

    // Steps of 37 in 0...240 go up and down, and from frame 241 on every level comes again.
    for frame in 0..600u32 {
        let level = -f64::from(frame * 37 % 241) / 2.0;
        page.push(level);
        levels.add(level);
        assert_eq!(levels.len(), page.len());
        assert_eq!(levels.measure(), measure(&page), "after frame {frame}");
    }
}
