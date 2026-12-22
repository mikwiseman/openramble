//! One recording as one page: a single file that opens in any browser, without
//! the internet, and looks like Ramble.
//!
//! The page is what a person sends to someone else, so it carries everything
//! with it: the words, the sound, the font and the drawing. It asks no server
//! for anything, and its content policy says so to the browser. Without scripts,
//! as in the preview of a mail program, it still reads and plays, because every
//! word is plain HTML and the sound is a plain player; scripts let the page
//! follow the voice and the reeds move.
//!
//! The crate reads and writes nothing. The app hands over what is on the page,
//! already in the person's language, and gets text back.

mod notes;

use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::fmt::Write;

const STYLE: &str = include_str!("page.css");
const SCRIPT: &str = include_str!("page.js");
/// The drawing is the apps' own, not a copy of it.
const REEDS: &str = include_str!("../../../apps/desktop/ui/reeds.js");
const FIELD: &str = include_str!("../../../apps/desktop/ui/field.js");
const REGULAR: &[u8] = include_bytes!("../../../apps/desktop/ui/fonts/Onest-Regular.woff2");
const MEDIUM: &[u8] = include_bytes!("../../../apps/desktop/ui/fonts/Onest-Medium.woff2");

/// Reeds in the field, each one a slice of the recording.
const REEDS_IN_FIELD: usize = 96;
/// The mean loudness of a slice, 0 to 255, below which nobody spoke in it.
const QUIETEST_VOICE: f64 = 1.0;
/// One person who goes on talking gets a new time after this many seconds.
const LONGEST_TURN: f64 = 90.0;

/// What is on the page.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Recording {
    /// The language of the page's own words, such as `en`.
    pub language: String,
    pub title: String,
    /// When it was and how long, as the person's language writes it.
    pub when: String,
    pub seconds: f64,
    pub lines: Vec<Line>,
    /// How loud it was, evenly over the whole recording: 0 is silence.
    pub loudness: Vec<u8>,
    /// What was made of the recording, in Markdown. A time in brackets, such as
    /// `[12:31]`, leads to that moment.
    pub notes: Option<String>,
    /// The type of the sound, such as `audio/mp4`, when the page carries it.
    pub sound: Option<String>,
    pub words: Words,
}

/// One stretch of speech.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Line {
    /// Who said it, or nothing where only one person speaks.
    pub speaker: String,
    pub start: f64,
    /// Empty where the sound could not be turned into words.
    pub text: String,
}

/// The page's own words.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Words {
    pub play: String,
    pub pause: String,
    pub copy: String,
    pub copied: String,
    /// In place of words that were not recognized.
    pub missing: String,
    /// Shown when a part of the recording has no words yet.
    pub unfinished: Option<String>,
    /// The field, for someone who does not see it.
    pub field: String,
    /// The last line: what made this page.
    pub made: String,
}

/// The page around the sound. With sound, the file is `before`, the sound in
/// base64, and `after`; without, `after` follows `before` at once.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Page {
    pub before: String,
    pub after: String,
}

impl Page {
    /// The whole file, for a sound that is in memory.
    pub fn with(&self, sound: &[u8]) -> String {
        format!("{}{}{}", self.before, STANDARD.encode(sound), self.after)
    }
}

pub fn render(recording: &Recording) -> Page {
    let script = script();
    let style = style();
    let language = if recording.language.is_empty() {
        "en"
    } else {
        &recording.language
    };
    let direction = if language.starts_with("he") {
        "rtl"
    } else {
        "ltr"
    };
    let words = &recording.words;
    // A recording without a name is called by its moment.
    let (title, when) = match (recording.title.trim(), recording.when.trim()) {
        ("", "") => ("Ramble", ""),
        ("", when) => (when, ""),
        named => named,
    };
    let mut page = String::with_capacity(style.len() + script.len() + 64 * 1024);

    let _ = write!(
        page,
        concat!(
            "<!doctype html>\n",
            "<html lang=\"{language}\" dir=\"{direction}\">\n<head>\n",
            "<meta charset=\"utf-8\">\n",
            "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; ",
            "style-src {style_hash}; script-src {script_hash}; font-src data:; media-src data: blob:; ",
            "base-uri 'none'; form-action 'none'\">\n",
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n",
            "<meta name=\"color-scheme\" content=\"light dark\">\n",
            "<meta name=\"robots\" content=\"noindex\">\n",
            "<meta name=\"referrer\" content=\"no-referrer\">\n",
            "<meta name=\"generator\" content=\"Ramble\">\n",
            "<title>{title}</title>\n<style>{style}</style>\n</head>\n<body>\n<main>\n",
            "<header>\n<h1 dir=\"auto\">{title}</h1>\n<div class=\"when\"><span>{when}</span>",
            "<button type=\"button\" class=\"copy\" data-copied=\"{copied}\" hidden>{copy}</button></div>\n</header>\n",
        ),
        language = escape(language),
        direction = direction,
        style_hash = hash(&style),
        script_hash = hash(&script),
        title = escape(title),
        when = escape(when),
        copy = escape(&words.copy),
        copied = escape(&words.copied),
        style = style,
    );

    field(&mut page, recording);
    if let Some(notes) = recording
        .notes
        .as_deref()
        .filter(|it| !it.trim().is_empty())
    {
        page.push_str("<section class=\"notes\" dir=\"auto\">\n");
        notes::write(&mut page, notes, recording);
        page.push_str("</section>\n");
    }
    if let Some(unfinished) = words.unfinished.as_deref() {
        let _ = writeln!(page, "<p class=\"unfinished\">{}</p>", escape(unfinished));
    }
    said(&mut page, recording);
    let _ = write!(page, "<footer>{}</footer>\n</main>\n", escape(&words.made));
    if recording.sound.is_some() {
        let _ = write!(
            page,
            concat!(
                "<div class=\"bar\" hidden><button type=\"button\" class=\"play\" data-play=\"{play}\" data-pause=\"{pause}\" aria-label=\"{play}\">",
                "<svg viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path class=\"goes\" d=\"M8 5.6v12.8a.9.9 0 0 0 1.37.77l10.4-6.4a.9.9 0 0 0 0-1.54L9.37 4.83A.9.9 0 0 0 8 5.6z\"/>",
                "<path class=\"stands\" d=\"M8 5h2.6v14H8zM13.4 5H16v14h-2.6z\"/></svg></button>",
                "<span class=\"clock\"><b>0:00</b> / {length}</span></div>\n"
            ),
            play = escape(&words.play),
            pause = escape(&words.pause),
            length = clock(recording.seconds),
        );
    }

    let tail = format!("<script type=\"module\">{script}</script>\n</body>\n</html>\n");
    match &recording.sound {
        None => Page {
            before: page,
            after: tail,
        },
        Some(kind) => {
            let _ = write!(
                page,
                "<audio id=\"sound\" controls preload=\"none\" src=\"data:{};base64,",
                escape(kind)
            );
            Page {
                before: page,
                after: format!("\"></audio>\n{tail}"),
            }
        }
    }
}

/// The recording as a field: one reed for each slice, as tall as it was loud.
/// This picture stands upright; scripts put the moving one in its place.
fn field(page: &mut String, recording: &Recording) {
    let slices = slices(&recording.loudness);
    if slices.iter().all(|&loud| loud == 0) {
        return;
    }
    let list: Vec<String> = slices.iter().map(u32::to_string).collect();
    let _ = write!(
        page,
        concat!(
            "<figure class=\"field\" role=\"img\" aria-label=\"{name}\" ",
            "data-seconds=\"{seconds:.1}\" data-loudness=\"{list}\">\n",
            "<svg viewBox=\"0 0 960 200\" preserveAspectRatio=\"none\" aria-hidden=\"true\">"
        ),
        name = escape(&recording.words.field),
        seconds = recording.seconds,
        list = list.join(","),
    );
    let best = f64::from(*slices.iter().max().unwrap_or(&1)).max(1.0);
    for (at, &loud) in slices.iter().enumerate() {
        let x = at as f64 * 10.0 + 5.0;
        let long = if loud == 0 {
            5.0
        } else {
            200.0 * (0.1 + 0.78 * (f64::from(loud) / best).sqrt())
        };
        let tip = x + (at as f64 * 2.4).sin() * 0.06 * long;
        let _ = write!(
            page,
            "<path d=\"M{:.1} 199L{:.1} {:.1}L{:.1} 199z\"/>",
            x - 1.5,
            tip,
            199.0 - long,
            x + 1.5
        );
    }
    let _ = write!(
        page,
        "</svg>\n<figcaption><span class=\"from\">0:00</span><span class=\"to\">{}</span></figcaption>\n</figure>\n",
        clock(recording.seconds)
    );
}

/// How loud a recording was, from its `peaks.bin`: one value for every tenth of
/// a second, the louder of its channels. Nothing, when it is not such a file.
pub fn loudness(peaks: &[u8]) -> Vec<u8> {
    let (Some(b"ORPK"), Some(channels)) = (peaks.get(..4), peaks.get(6..8)) else {
        return Vec::new();
    };
    let channels = usize::from(u16::from_le_bytes([channels[0], channels[1]])).max(1);
    let buckets = peaks.get(16..).unwrap_or_default().chunks_exact(channels);
    buckets
        .map(|one| one.iter().copied().max().unwrap_or(0))
        .collect()
}

/// The longest name a file system takes is 255 bytes; this leaves room for a
/// number and the ending.
const LONGEST_NAME: usize = 240;

/// A name for the file that every system takes.
pub fn file_name(title: &str) -> String {
    let safe: String = title
        .chars()
        .map(|letter| match letter {
            ':' => '.',
            '/' | '\\' | '|' => '-',
            '*' | '?' | '"' | '<' | '>' => ' ',
            _ if letter.is_control() || turns(letter) => ' ',
            _ => letter,
        })
        .collect();
    let words: Vec<&str> = safe.split_whitespace().collect();
    let mut bytes = 0;
    let short: String = words
        .join(" ")
        .chars()
        .take(80)
        .take_while(|letter| {
            bytes += letter.len_utf8();
            bytes <= LONGEST_NAME
        })
        .collect();
    match short.trim_matches(|end: char| end == '.' || end == ' ') {
        "" => "Ramble.html".to_owned(),
        name => format!("{name}.html"),
    }
}

/// Marks that turn the direction of what comes after them. In a file's name
/// they can make one ending look like another.
fn turns(letter: char) -> bool {
    matches!(letter, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
}

/// The loudness in as many slices as the field has reeds, measured against the
/// loudest one, which is 1000. It grows with the square, because the drawing
/// takes the root. A slice with any voice in it is at least 1, so that someone
/// who speaks softly beside someone loud is not drawn as silence.
pub fn slices(loudness: &[u8]) -> Vec<u32> {
    let count = REEDS_IN_FIELD.min(loudness.len());
    let means: Vec<f64> = (0..count)
        .map(|at| {
            let from = at * loudness.len() / count;
            let to = ((at + 1) * loudness.len() / count).max(from + 1);
            let sum: u64 = loudness[from..to].iter().map(|&one| u64::from(one)).sum();
            sum as f64 / (to - from) as f64
        })
        .collect();
    let best = means.iter().copied().fold(0.0, f64::max);
    means
        .iter()
        .map(|&mean| match (mean / best).powi(2) * 1000.0 {
            share if mean >= QUIETEST_VOICE => share.round().max(1.0) as u32,
            _ => 0,
        })
        .collect()
}

/// Everything that was said, one turn after the other.
fn said(page: &mut String, recording: &Recording) {
    page.push_str("<section class=\"said\">\n");
    let mut open: Option<(&str, f64)> = None;
    for (at, line) in recording.lines.iter().enumerate() {
        let same = open.is_some_and(|(speaker, since)| {
            speaker == line.speaker && line.start - since < LONGEST_TURN
        });
        if !same {
            if open.is_some() {
                page.push_str("</div></article>\n");
            }
            open = Some((&line.speaker, line.start));
            page.push_str("<article><header>");
            if !line.speaker.is_empty() {
                let _ = write!(page, "<b dir=\"auto\">{}</b>", escape(&line.speaker));
            }
            let _ = write!(
                page,
                "{}</header><div dir=\"auto\">",
                moment(line.start, &clock(line.start), at)
            );
        }
        let (class, text) = if line.text.trim().is_empty() {
            (" class=\"missing\"", recording.words.missing.as_str())
        } else {
            ("", line.text.trim())
        };
        let _ = write!(
            page,
            "<p id=\"line-{at}\" data-at=\"{:.2}\"{class}>{}</p>",
            line.start,
            escape(text)
        );
    }
    if open.is_some() {
        page.push_str("</div></article>\n");
    }
    page.push_str("</section>\n");
}

/// A time that leads to its moment, which is in line number `line`.
fn moment(at: f64, text: &str, line: usize) -> String {
    format!("<a class=\"at\" href=\"#line-{line}\" data-at=\"{at:.2}\">{text}</a>")
}

/// `4:05`, or `1:02:05` past an hour.
fn clock(seconds: f64) -> String {
    let all = seconds.max(0.0).floor() as u64;
    let (hours, minutes, seconds) = (all / 3600, all / 60 % 60, all % 60);
    if hours > 0 {
        format!("{hours}:{minutes:02}:{seconds:02}")
    } else {
        format!("{minutes}:{seconds:02}")
    }
}

/// The drawing, its place on the page, and the page's own part, as one module.
fn script() -> String {
    let field: String = FIELD
        .lines()
        .filter(|line| !line.starts_with("import "))
        .flat_map(|line| [line, "\n"])
        .collect();
    unix(&format!("{REEDS}\n{field}\n{SCRIPT}"))
}

/// A browser reads every line ending as a line feed before it checks the hash
/// of a block, and Git on Windows can write these files with two characters.
fn unix(block: &str) -> String {
    block.replace("\r\n", "\n").replace('\r', "\n")
}

fn style() -> String {
    let face = |weight: u16, font: &[u8]| {
        format!(
            "@font-face{{font-family:Onest;font-weight:{weight};src:url(data:font/woff2;base64,{}) format(\"woff2\")}}\n",
            STANDARD.encode(font)
        )
    };
    let style = format!("{}{}{STYLE}", face(400, REGULAR), face(500, MEDIUM));
    unix(&style)
}

/// How a content policy names one block it allows.
fn hash(block: &str) -> String {
    format!(
        "'sha256-{}'",
        STANDARD.encode(Sha256::digest(block.as_bytes()))
    )
}

/// Text as HTML shows it, whatever is in it.
fn escape(text: &str) -> String {
    let mut safe = String::with_capacity(text.len());
    for letter in text.chars() {
        match letter {
            '&' => safe.push_str("&amp;"),
            '<' => safe.push_str("&lt;"),
            '>' => safe.push_str("&gt;"),
            '"' => safe.push_str("&quot;"),
            '\'' => safe.push_str("&#39;"),
            // Nothing to see, and HTML allows none of them.
            _ if letter.is_control() && !letter.is_whitespace() => {}
            _ => safe.push(letter),
        }
    }
    safe
}

#[cfg(test)]
mod tests;
