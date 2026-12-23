//! `measure MODEL`: how long the net takes for each line, the best and the
//! middle of 50 tries, and how much memory the program had at most.

use crossing_out::Tagger;
use std::time::{Duration, Instant};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let model = std::env::args().nth(1).ok_or("measure MODEL < lines")?;
    let start = Instant::now();
    let bytes = std::fs::read(model)?;
    let read = start.elapsed();
    let tagger = Tagger::new(&bytes)?;
    println!("read {read:.1?}, opened {:.1?}", start.elapsed() - read);
    for line in std::io::stdin().lines() {
        let line = line?;
        let words: Vec<&str> = line.split_whitespace().collect();
        let mut times: Vec<Duration> = (0..50)
            .map(|_| {
                let start = Instant::now();
                std::hint::black_box(tagger.chances(&words));
                start.elapsed()
            })
            .collect();
        times.sort_unstable();
        println!("{} words: {:.1?}, {:.1?}", words.len(), times[0], times[25]);
    }
    // Linux only; elsewhere the line is not there.
    let status = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
    for line in status.lines().filter(|line| line.starts_with("VmHWM")) {
        println!("{line}");
    }
    Ok(())
}
