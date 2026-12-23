//! `chances MODEL`: lines of words with one space between them in, and for each
//! line how surely every word goes. `compare.py` holds it against PyTorch.

use crossing_out::Tagger;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let model = std::env::args().nth(1).ok_or("chances MODEL < lines")?;
    let bytes = std::fs::read(model)?;
    let tagger = Tagger::new(&bytes)?;
    for line in std::io::stdin().lines() {
        let line = line?;
        let words: Vec<&str> = line.split(' ').collect();
        let chances = tagger.chances(&words);
        let chances: Vec<String> = chances.iter().map(|x| format!("{x:.6}")).collect();
        println!("{}", chances.join(" "));
    }
    Ok(())
}
