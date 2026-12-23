//! `crossing-out MODEL [--clean]`: lines of text in, and the same lines out,
//! with the words that go in [brackets], or without them.

use crossing_out::{remaining, Tagger, Word};
use std::io::Write;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut arguments: Vec<String> = std::env::args().skip(1).collect();
    let before = arguments.len();
    arguments.retain(|argument| argument != "--clean");
    let clean = arguments.len() < before;
    let [model] = arguments.as_slice() else {
        return Err("crossing-out MODEL [--clean] < lines of text".into());
    };

    let bytes = std::fs::read(model)?;
    let tagger = Tagger::new(&bytes)?;
    for line in std::io::stdin().lines() {
        let line = line?;
        let words = tagger.mark(&line);
        let line = match clean {
            true => remaining(&line, &words),
            false => bracketed(&line, &words),
        };
        writeln!(std::io::stdout(), "{line}")?;
    }
    Ok(())
}

fn bracketed(text: &str, words: &[Word]) -> String {
    let mut line = String::new();
    let mut end = 0;
    for run in words.chunk_by(|left, right| left.goes == right.goes) {
        let (from, to) = (run[0].at.start, run[run.len() - 1].at.end);
        line.push_str(&text[end..from]);
        match run[0].goes {
            true => line.extend(["[", &text[from..to], "]"]),
            false => line.push_str(&text[from..to]),
        }
        end = to;
    }
    line + &text[end..]
}
