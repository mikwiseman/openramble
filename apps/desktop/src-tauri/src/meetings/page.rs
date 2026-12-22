//! A recording as one page that a person can send to someone else.

use super::format::{
    MeetingChannel, MeetingRecordingMetadata, MeetingTranscript, MeetingTranscriptionState,
    MeetingUtterance,
};
use super::sound;
use crate::l10n::Words;
use ramble_page::{file_name, loudness, render, Line, Page, Recording};
use std::collections::BTreeSet;
use std::fs::OpenOptions;
use std::io::{self, Write};
use std::path::{Path, PathBuf};

/// What the page shows, from the files of a recording. `title` and `when` come
/// from the app's own page, which writes dates as the language does.
pub fn page_of(
    meta: &MeetingRecordingMetadata,
    transcript: &MeetingTranscript,
    peaks: &[u8],
    has_sound: bool,
    [title, when]: [String; 2],
    words: &Words,
) -> Page {
    let say = |id| words.say(id, &[]);
    let speaker = |line: &MeetingUtterance| {
        line.speaker_id
            .as_ref()
            .and_then(|id| meta.speaker_names.get(id))
            .filter(|name| !name.trim().is_empty())
            .cloned()
            .unwrap_or_else(|| {
                say(match line.channel {
                    MeetingChannel::Microphone => "page.me",
                    MeetingChannel::System => "meetings.them",
                })
            })
    };
    let mut lines: Vec<Line> = transcript
        .utterances
        .iter()
        .filter(|line| line.is_failed || !line.text.trim().is_empty())
        .map(|line| Line {
            speaker: speaker(line),
            start: line.start,
            text: line.text.trim().to_owned(),
        })
        .collect();
    // One voice in the whole recording needs no name beside every paragraph.
    let voices: BTreeSet<&str> = lines.iter().map(|line| line.speaker.as_str()).collect();
    if voices.len() < 2 {
        lines.iter_mut().for_each(|line| line.speaker.clear());
    }
    render(&Recording {
        language: words.language().code.to_owned(),
        title,
        when,
        seconds: meta.duration,
        lines,
        loudness: loudness(peaks),
        notes: None,
        sound: has_sound.then(|| sound::KIND.to_owned()),
        words: ramble_page::Words {
            play: say("page.play"),
            pause: say("page.pause"),
            copy: say("history.copy"),
            copied: say("history.copied"),
            missing: say("page.missing"),
            unfinished: (meta.transcription_state == MeetingTranscriptionState::Partial)
                .then(|| say("meetings.partial")),
            field: say("page.field"),
            made: say("page.made"),
        },
    })
}

/// Writes `page` into `folder` under the name of the recording, beside whatever
/// has that name already, and returns where it is.
pub fn save(folder: &Path, title: &str, page: &str) -> io::Result<PathBuf> {
    let name = file_name(title);
    let plain = name.trim_end_matches(".html");
    for number in 1..1_000 {
        let path = folder.join(match number {
            1 => name.clone(),
            _ => format!("{plain} {number}.html"),
        });
        match OpenOptions::new().write(true).create_new(true).open(&path) {
            Ok(mut file) => {
                let written = file.write_all(page.as_bytes()).and_then(|()| file.flush());
                if let Err(error) = written {
                    // Half a page is not a page.
                    let _ = std::fs::remove_file(&path);
                    return Err(error);
                }
                return Ok(path);
            }
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
    }
    Err(io::ErrorKind::AlreadyExists.into())
}
