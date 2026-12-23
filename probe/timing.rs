
#[cfg(test)]
mod timing {
    use super::*;

    /// The old way (paste) and the new one (insert) in turns, into the window in front.
    #[test]
    fn an_unmoved_window() {
        let front = target().expect("a window in front");
        println!("in front: {:?}", front.app_id());
        let mut took = [Vec::new(), Vec::new()];
        for turn in 0..82 {
            let began = Instant::now();
            let done = if turn % 2 == 0 { paste("a", &front) } else { insert("a", Some(front.clone())) };
            let ms = began.elapsed().as_secs_f64() * 1000.0;
            done.expect("it was pasted");
            if turn > 1 {
                took[turn % 2].push(ms);
            }
            std::thread::sleep(Duration::from_millis(1100));
        }
        for (name, took) in ["old", "new"].iter().zip(&mut took) {
            took.sort_by(f64::total_cmp);
            println!("{name}: n {} p50 {:.2} p90 {:.2} max {:.2} ms", took.len(), took[took.len() / 2], took[took.len() * 9 / 10], took[took.len() - 1]);
        }
    }
}
