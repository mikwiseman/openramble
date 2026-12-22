//! The little Markdown that notes are written in: headings, lists, boxes, bold
//! words and paragraphs. A time in brackets leads to its moment. Everything
//! else is shown as it was written.

use super::{escape, moment, Recording};

pub fn write(page: &mut String, notes: &str, recording: &Recording) {
    let mut list: Option<&str> = None;
    let mut paragraph: Vec<&str> = Vec::new();
    for line in notes.lines().map(str::trim).chain([""]) {
        let item = item(line);
        let heading = line
            .strip_prefix('#')
            .map(|rest| rest.trim_start_matches('#'))
            .filter(|rest| rest.starts_with(' '));
        if (item.is_some() || heading.is_some() || line.is_empty()) && !paragraph.is_empty() {
            page.push_str("<p>");
            page.push_str(&words(&paragraph.join(" "), recording));
            page.push_str("</p>\n");
            paragraph.clear();
        }
        let kind = item.map(|(kind, _, _)| kind);
        if list != kind && !(line.is_empty() && list.is_some()) {
            if let Some(open) = list {
                page.push_str(&format!("</{open}>\n"));
            }
            if let Some(kind) = kind {
                page.push_str(&format!("<{kind}>\n"));
            }
            list = kind;
        }
        if let Some((_, class, text)) = item {
            page.push_str(&format!("<li{class}>{}</li>\n", words(text, recording)));
        } else if let Some(text) = heading {
            page.push_str(&format!("<h2>{}</h2>\n", words(text.trim(), recording)));
        } else if !line.is_empty() {
            paragraph.push(line);
        }
    }
    if let Some(open) = list {
        page.push_str(&format!("</{open}>\n"));
    }
}

/// The list a line belongs to, how its item looks, and its text.
fn item(line: &str) -> Option<(&'static str, &'static str, &str)> {
    for mark in ["- ", "* "] {
        if let Some(text) = line.strip_prefix(mark) {
            for (open, class) in [
                ("[ ] ", " class=\"to-do\""),
                ("[x] ", " class=\"to-do done\""),
                ("[X] ", " class=\"to-do done\""),
            ] {
                if let Some(text) = text.strip_prefix(open) {
                    return Some(("ul", class, text));
                }
            }
            return Some(("ul", "", text));
        }
    }
    let digits = line.bytes().take_while(u8::is_ascii_digit).count();
    let text = line[digits..].strip_prefix(". ")?;
    (1..=3).contains(&digits).then_some(("ol", "", text))
}

/// Bold words and times inside a line.
fn words(text: &str, recording: &Recording) -> String {
    let mut shown = String::new();
    let mut rest = text;
    while let Some(at) = rest.find(['*', '[']) {
        shown.push_str(&escape(&rest[..at]));
        let here = &rest[at..];
        if let Some((bold, after)) = here
            .strip_prefix("**")
            .and_then(|inside| inside.split_once("**"))
            .filter(|(bold, _)| !bold.trim().is_empty())
        {
            shown.push_str(&format!("<b>{}</b>", words(bold, recording)));
            rest = after;
        } else if let Some((time, place, after)) = here
            .strip_prefix('[')
            .and_then(|inside| inside.split_once(']'))
            .and_then(|(time, after)| Some((time, place(time, recording)?, after)))
        {
            let (at, line) = place;
            shown.push_str(&moment(at, time, line));
            rest = after;
        } else {
            shown.push_str(&here[..1]);
            rest = &here[1..];
        }
    }
    shown.push_str(&escape(rest));
    shown
}

/// The moment a written time names, and the line that was being said then.
fn place(time: &str, recording: &Recording) -> Option<(f64, usize)> {
    let at = time_of(time).filter(|&at| at <= recording.seconds)?;
    // A written time has lost its fraction, so its second counts whole.
    let line = recording
        .lines
        .iter()
        .rposition(|line| line.start < at + 1.0)?;
    Some((at, line))
}

/// `4:05` or `1:02:05` in seconds.
fn time_of(text: &str) -> Option<f64> {
    let parts: Vec<&str> = text.split(':').collect();
    if !(2..=3).contains(&parts.len()) {
        return None;
    }
    let mut seconds = 0_u32;
    for (at, part) in parts.iter().enumerate() {
        let fits = part.len() == 2 || at == 0 && (1..=2).contains(&part.len());
        if !fits || !part.bytes().all(|digit| digit.is_ascii_digit()) {
            return None;
        }
        let number: u32 = part.parse().ok()?;
        if at > 0 && number > 59 {
            return None;
        }
        seconds = seconds * 60 + number;
    }
    Some(f64::from(seconds))
}
