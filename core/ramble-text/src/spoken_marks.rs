//! Joins the marks said inside an address, a file name or a command, also
//! where a short pause made the recognizer break them apart.
//!
//! The Swift twin is `SpokenMarks.swift`. It runs before [`crate::written`],
//! which then finds whole domains to make addresses and links of:
//!
//! - "gmail. Dot com" is "gmail.com", "deployment dot yaml" is
//!   "deployment.yaml", "ramble. Dot is" is "ramble.is".
//! - "https. Colon slash, slash example.com" loses its pauses, and so does
//!   "local host, colon 3000", which is "localhost colon 3000".
//! - "user underscore id" is "user_id".
//! - "git commit dash m" is "git commit -m", "dash dash dry dash run" is
//!   "--dry-run".
//! - "a $4.29 error" is "a 429 error": the recognizer writes a status code as
//!   a price.
//!
//! **When in doubt, keep.** "A red dot in the middle", "the dot com bubble",
//! "an underscore at the end" and "a dash of salt" stay words, and nothing
//! in backticks, a path or a flag is touched.

use crate::written::{self, Piece, Pieces};

/// Domain endings that are no English word, and file name endings.
#[rustfmt::skip]
const PLAIN_ENDINGS: &[&str] = &[
    "com", "org", "net", "edu", "gov", "io", "ai", "dev", "app", "co", "uk", "de", "fr", "ru", "ua", "kz", "eu", "xyz",
    "yaml", "yml", "json", "toml", "txt", "md", "py", "js", "ts", "tsx", "jsx", "html", "css", "swift", "rs", "sh",
    "csv", "pdf", "xml", "sql", "kt", "rb", "php", "ini", "cfg", "conf", "lock", "png", "jpg", "jpeg", "svg", "mp3",
    "mp4", "wav", "zip", "docx", "xlsx", "pptx", "gguf", "ipynb", "env",
];

/// Domain endings that are words too: only after a mark the recognizer put
/// there ("ramble. Dot is"), or in an address or a link.
#[rustfmt::skip]
const WORD_ENDINGS: &[&str] = &[
    "is", "me", "it", "in", "at", "be", "no", "us", "info", "team", "design", "school", "store", "site", "studio",
    "online", "cloud", "email", "tech",
];

/// What stands before a "dot" or an "underscore" that is itself meant.
#[rustfmt::skip]
const NO_NAMES: &[&str] = &[
    "the", "a", "an", "this", "that", "each", "every", "one", "no", "another", "first", "second", "last", "red", "blue",
    "green", "black", "white", "yellow", "little", "small", "big", "single", "double", "leading", "trailing", "with",
    "and", "or", "of", "to", "in", "on", "by", "use", "add", "is", "called", "as", "without", "put", "type", "say",
    "then", "not", "remove", "it", "any", "polka", "tiny", "i", "you", "we", "they", "which", "will", "can", "must",
    "should", "also",
];

/// What stands after an "underscore" that is itself meant, or that is a verb:
/// "the results underscore how".
#[rustfmt::skip]
const NO_ENDINGS: &[&str] = &[
    "character", "characters", "symbol", "sign", "key", "is", "in", "between", "and", "or", "before", "after", "to",
    "at", "for", "instead", "not", "here", "there", "on", "as", "with", "the", "a", "then", "an", "its", "their",
    "his", "her", "our", "your", "my", "how", "why", "what", "that", "this", "these", "those", "both", "just",
];

/// Programs that take options.
#[rustfmt::skip]
const COMMANDS: &[&str] = &[
    "git", "npm", "npx", "pnpm", "yarn", "docker", "kubectl", "curl", "ls", "rm", "cp", "mv", "grep", "cargo", "pip",
    "python", "ssh", "brew", "tar", "chmod", "helm", "terraform", "claude", "codex", "ffmpeg", "uv", "sudo", "psql",
    "commit", "install",
];

/// Options of several words: "dash dash dry run".
const LONG_OPTIONS: &[&[&str]] = &[
    &["dry", "run"],
    &["no", "verify"],
    &["no", "edit"],
    &["force", "with", "lease"],
    &["warnings", "as", "errors"],
    &["all", "targets"],
    &["set", "upstream"],
    &["build", "tests"],
    &["package", "path"],
];

/// Short words that are never an option.
const NO_OPTIONS: &[&str] = &[
    "and", "the", "is", "to", "or", "in", "of", "for", "so", "we", "i",
];

const LINK_BEFORE: &[&str] = &["at", "visit", "open", "to", "www", "on"];

const STATUS_CODES: &[&str] = &[
    "400", "401", "402", "403", "404", "405", "409", "410", "418", "422", "429", "500", "501",
    "502", "503", "504",
];

/// Join the marks said in `text`.
pub fn join(text: &str) -> String {
    let lower = text.to_lowercase();
    if !["dot", "colon", "underscore", "dash", "$", "plus", ".co"]
        .iter()
        .any(|mark| lower.contains(mark))
    {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    let items = &mut pieces.items;
    let mut changed = join_dots(items);
    changed |= join_country_endings(items);
    changed |= join_plus(items);
    changed |= join_schemes(items);
    changed |= join_underscores(items);
    changed |= join_options(items);
    changed |= write_status_codes(items);
    if changed {
        pieces.rendered()
    } else {
        text.to_string()
    }
}

/// The word at `index`, or nothing where no rule may look.
fn word(items: &[Piece], index: usize) -> String {
    items
        .get(index)
        .filter(|piece| !piece.locked)
        .map(Piece::word)
        .unwrap_or_default()
}

/// Whether the piece has no more than the mark a short pause leaves.
fn has_pause_mark(piece: &Piece) -> bool {
    matches!(piece.tail(), "" | "." | ",")
}

fn is_name_part(text: &str) -> bool {
    text.chars().any(|c| c.is_ascii_alphanumeric())
        && text
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c))
}

/// Replace the pieces from `start` to `end` with `text`.
fn replace(items: &mut Vec<Piece>, start: usize, end: usize, text: String) {
    items[start].text = text;
    items.drain(start + 1..=end);
}

/// "gmail. Dot com", "main dot py".
fn join_dots(items: &mut Vec<Piece>) -> bool {
    let mut changed = false;
    let mut index = 1;
    while index + 1 < items.len() {
        let name = word(items, index - 1);
        let ending = word(items, index + 1);
        let is_dot = word(items, index) == "dot"
            && has_pause_mark(&items[index])
            && has_pause_mark(&items[index - 1])
            && is_name_part(items[index - 1].core())
            && !NO_NAMES.contains(&name.as_str());
        let has_mark = !items[index - 1].tail().is_empty() || !items[index].tail().is_empty();
        let in_a_link = index >= 2 && LINK_BEFORE.contains(&word(items, index - 2).as_str())
            || word(items, index + 2) == "slash";
        let has_ending = PLAIN_ENDINGS.contains(&ending.as_str())
            || (WORD_ENDINGS.contains(&ending.as_str()) && (has_mark || in_a_link))
            || ending.split('.').count() > 1 && written::is_domain(&ending);
        // "Main dot pie" sounds like "main dot py".
        let ending = match ending.as_str() {
            "pie" => "py".to_string(),
            "jason" => "json".to_string(),
            _ => ending,
        };
        if is_dot && (has_ending || matches!(ending.as_str(), "py" | "json")) {
            let joined = format!(
                "{}.{ending}{}",
                items[index - 1].core(),
                items[index + 1].tail()
            );
            replace(items, index - 1, index + 1, joined);
            changed = true;
            // "News dot ycombinator dot com": the word before may belong to it.
            index = index.saturating_sub(2).max(1);
        } else {
            index += 1;
        }
    }
    changed
}

/// "company.co. uk" after a pause.
fn join_country_endings(items: &mut Vec<Piece>) -> bool {
    let mut changed = false;
    let mut index = 0;
    while index + 1 < items.len() {
        let country = word(items, index + 1);
        let fits = items[index].tail() == "."
            && ((word(items, index).ends_with(".co")
                && matches!(
                    country.as_str(),
                    "uk" | "jp" | "nz" | "za" | "in" | "kr" | "il"
                ))
                || (word(items, index).ends_with(".com")
                    && matches!(country.as_str(), "au" | "br" | "tr" | "mx" | "sg")));
        if fits {
            let joined = format!("{}{country}{}", items[index].text, items[index + 1].tail());
            replace(items, index, index + 1, joined);
            changed = true;
        }
        index += 1;
    }
    changed
}

/// "plus 49-3023125-012", "plus one 212-555-0178".
fn join_plus(items: &mut Vec<Piece>) -> bool {
    let digits = |items: &[Piece], index: usize| -> usize {
        let core = items.get(index).map_or("", Piece::core);
        let fits = core.starts_with(|c: char| c.is_ascii_digit())
            && core.chars().all(|c| c.is_ascii_digit() || c == '-');
        if fits && core.contains('-') {
            core.chars().filter(char::is_ascii_digit).count()
        } else {
            0
        }
    };
    let mut changed = false;
    let mut index = 0;
    while index + 1 < items.len() {
        if word(items, index) == "plus" && items[index].tail().is_empty() {
            let is_one = matches!(word(items, index + 1).as_str(), "one" | "1")
                && items[index + 1].tail().is_empty();
            if digits(items, index + 1) >= 8 {
                let joined = format!("+{}", items[index + 1].text);
                replace(items, index, index + 1, joined);
                changed = true;
            } else if is_one && digits(items, index + 2) == 10 {
                let joined = format!("+1 {}", items[index + 2].text);
                replace(items, index, index + 2, joined);
                changed = true;
            }
        }
        index += 1;
    }
    changed
}

/// "https. Colon slash, slash example.com" and "local host, colon 3000": the
/// pauses go, and `written` makes the link.
fn join_schemes(items: &mut Vec<Piece>) -> bool {
    let mut changed = false;
    let mut index = 0;
    while index < items.len() {
        let first = word(items, index);
        let said: &[&str] = match first.as_str() {
            "http" | "https" => &["colon", "slash", "slash"],
            // "Local host" in two words counts only with a port after it.
            "local" if word(items, index + 1) == "host" => &["host", "colon"],
            "localhost" => &["colon"],
            _ => &[],
        };
        let last = index + said.len();
        let is_said = !said.is_empty()
            && last + 1 < items.len()
            && !items[last + 1].locked
            && (0..said.len()).all(|at| word(items, index + 1 + at) == said[at])
            && (index..=last).all(|at| has_pause_mark(&items[at]))
            && (first.starts_with("http")
                || items[last + 1]
                    .core()
                    .starts_with(|c: char| c.is_ascii_digit()));
        if is_said {
            for (at, plain) in said.iter().enumerate() {
                let piece = &mut items[index + 1 + at];
                changed |= piece.text != *plain;
                piece.text = plain.to_string();
            }
            let host = if first == "local" {
                "localhost"
            } else {
                first.as_str()
            };
            changed |= items[index].text != host;
            items[index].text = host.to_string();
            if first == "local" {
                items.remove(index + 1);
            }
        }
        index += 1;
    }
    changed
}

/// "user underscore id".
fn join_underscores(items: &mut Vec<Piece>) -> bool {
    let mut changed = false;
    let mut index = 1;
    while index + 1 < items.len() {
        let name = word(items, index - 1);
        let ending = word(items, index + 1);
        if word(items, index) == "underscore"
            && items[index].tail().is_empty()
            && items[index - 1].tail().is_empty()
            && is_name_part(items[index - 1].core())
            && is_name_part(items[index + 1].core())
            && !NO_NAMES.contains(&name.as_str())
            && !NO_ENDINGS.contains(&ending.as_str())
        {
            let joined = format!("{}_{}", items[index - 1].core(), items[index + 1].text);
            replace(items, index - 1, index + 1, joined);
            changed = true;
        } else {
            index += 1;
        }
    }
    changed
}

/// "git commit dash m", "dash dash dry dash run" and "dash dash dry run".
fn join_options(items: &mut Vec<Piece>) -> bool {
    let mut changed = false;
    let mut index = 0;
    while index + 1 < items.len() {
        if word(items, index) != "dash" || !items[index].tail().is_empty() {
            index += 1;
            continue;
        }
        let is_long = word(items, index + 1) == "dash" && items[index + 1].tail().is_empty();
        let mut end = if is_long { index + 2 } else { index + 1 };
        let Some(name) = items
            .get(end)
            .filter(|piece| {
                !piece.locked && piece.core().chars().all(|c| c.is_ascii_alphanumeric())
            })
            .map(Piece::word)
            .filter(|name| !name.is_empty())
        else {
            index += 1;
            continue;
        };
        if is_long {
            let mut option = format!("--{name}");
            let known = LONG_OPTIONS.iter().find(|words| {
                words.iter().enumerate().all(|(at, said)| {
                    word(items, end + at) == *said
                        && (at + 1 == words.len() || items[end + at].tail().is_empty())
                })
            });
            if let Some(words) = known {
                option = format!("--{}", words.join("-"));
                end += words.len() - 1;
            }
            while items[end].tail().is_empty()
                && word(items, end + 1) == "dash"
                && items[end + 1].tail().is_empty()
                && !word(items, end + 2).is_empty()
                && word(items, end + 2) != "dash"
            {
                option = format!("{option}-{}", word(items, end + 2));
                end += 2;
            }
            option.push_str(items[end].tail());
            replace(items, index, end, option);
            changed = true;
        } else if name.len() <= 3
            && !NO_OPTIONS.contains(&name.as_str())
            && follows_a_command(items, index)
        {
            // "-m", but "-C" keeps the capital it was given.
            let option = format!("-{}", items[end].text);
            replace(items, index, end, option);
            changed = true;
        }
        index += 1;
    }
    changed
}

/// Whether a program was named a few words before, in the same sentence.
fn follows_a_command(items: &[Piece], index: usize) -> bool {
    (index.saturating_sub(6)..index)
        .rev()
        .take_while(|&at| !items[at].tail().contains(['.', '!', '?', ',', ':', ';']))
        .any(|at| COMMANDS.contains(&word(items, at).as_str()))
}

/// "a $4.29 error", "returns a $5.03".
fn write_status_codes(items: &mut [Piece]) -> bool {
    let mut changed = false;
    for index in 0..items.len() {
        let Some(code) = items[index]
            .core()
            .strip_prefix('$')
            .filter(|price| price.len() == 4 && price.as_bytes()[1] == b'.')
            .map(|price| price.replace('.', ""))
            .filter(|code| STATUS_CODES.contains(&code.as_str()))
        else {
            continue;
        };
        let is_code = |word: &str| {
            matches!(
                word,
                "error"
                    | "errors"
                    | "status"
                    | "response"
                    | "responses"
                    | "code"
                    | "http"
                    | "api"
                    | "endpoint"
                    | "returns"
                    | "server"
            )
        };
        let near = index.saturating_sub(3)..(index + 3).min(items.len());
        if !items[index].locked && near.clone().any(|at| is_code(&word(items, at))) {
            items[index].text = format!("{code}{}", items[index].tail());
            changed = true;
        }
    }
    changed
}

#[cfg(test)]
mod tests {
    use super::join;

    #[test]
    fn joins_marks_said_inside_a_name() {
        for (said, written) in [
            (
                "My email is anna at gmail. Dot com.",
                "My email is anna at gmail.com.",
            ),
            (
                "Send it to billing at ramble. Dot is.",
                "Send it to billing at ramble.is.",
            ),
            (
                "Write to sales at acme dot co dot uk.",
                "Write to sales at acme.co.uk.",
            ),
            ("Apply deployment dot yaml.", "Apply deployment.yaml."),
            ("Open main dot pie and fix it.", "Open main.py and fix it."),
            (
                "Write to anna at company.co. Uk today.",
                "Write to anna at company.co.uk today.",
            ),
            (
                "It was on news dot ycombinator dot com yesterday.",
                "It was on news.ycombinator.com yesterday.",
            ),
            (
                "Try plus one 212-555-0178, or plus 49-3023125-012.",
                "Try +1 212-555-0178, or +49-3023125-012.",
            ),
            ("Open main. Dot py and fix it.", "Open main.py and fix it."),
            (
                "Paste https. Colon slash, slash ramble. Dot. Is.",
                "Paste https colon slash slash ramble.is.",
            ),
            ("Open local host, colon 3000.", "Open localhost colon 3000."),
            (
                "Use the user underscore id column.",
                "Use the user_id column.",
            ),
            (
                "Run git commit dash m and push.",
                "Run git commit -m and push.",
            ),
            ("Use dash dash dry dash run first.", "Use --dry-run first."),
            (
                "Swift build dash dash warnings as errors, then dash dash all dash targets.",
                "Swift build --warnings-as-errors, then --all-targets.",
            ),
            (
                "Run it with dash dash no verify.",
                "Run it with --no-verify.",
            ),
            (
                "Run it with dash dash no. Edit it later.",
                "Run it with --no. Edit it later.",
            ),
            ("We got a $4.29 error.", "We got a 429 error."),
        ] {
            assert_eq!(join(said), written, "said: {said:?}");
            assert_eq!(join(written), written, "twice: {said:?}");
        }
    }

    #[test]
    fn keeps_marks_that_are_meant() {
        for text in [
            "There is a red dot in the middle.",
            "Draw a dot pie chart, plus one 5-1 score.",
            "The dot com bubble was in 2000.",
            "Put an underscore at the end.",
            "Add a dash of salt.",
            "The results underscore its value and underscore how it works.",
            "The dot is red. Dot it again.",
            "We made a dash for the door.",
            "It costs $4.29 a month.",
            "The colon is part of the body.",
            "Look at `main dot py` first.",
            "My local host, a friend, was late.",
        ] {
            assert_eq!(join(text), text);
        }
    }
}
