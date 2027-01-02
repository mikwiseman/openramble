//! Offline post-recording meeting transcription.
//!
//! Runs after a meeting stops (or on a crash-recovered recording):
//! 1. Reads the stereo 16 kHz `audio.wav` (`L = microphone`, `R = system`).
//! 2. Runs offline acoustic echo cancellation (`echo::remove_echo`) on the
//!    microphone track using the aligned system track — never mutating `audio.wav`.
//! 3. Plans segments for each channel with `MeetingSegmentPolicy` (`speechPeak`
//!    `0.02` mic / `0.005` system, `minimumSegment = 10 s`, `hardCap = 20 s`).
//! 4. Decodes every segment chronologically through `ramble-engine` (`ore`) and
//!    `ramble-text` Clean Verbatim meeting mode (`spoken_corrections = false`,
//!    preserving `"scratch that"` and one-word replies while removing fillers).
//! 5. Assembles readable speaker paragraphs (`MeetingUtteranceAssembler`) and
//!    writes `transcript.json` + updates `meta.json` atomically.

use super::echo::{remove_echo, EchoRemovalReport};
use super::format::{
    MeetingChannel, MeetingSegmentRef, MeetingTranscript, MeetingTranscriptionState,
};
use super::planner::{plan_channel_segments, DecodedSegment, MeetingUtteranceAssembler};
use super::store::MeetingStore;
use super::writer::read_stereo_wav;
use ramble_engine::{PieceRetry, Recognized};
use ramble_text::pipeline::TextPipeline;
use std::collections::HashMap;

/// Outcome of transcribing one stored meeting recording.
#[derive(Debug, Clone)]
pub struct TranscriptionOutcome {
    pub transcript: MeetingTranscript,
    pub state: MeetingTranscriptionState,
    pub echo_report: EchoRemovalReport,
}

/// Transcribe a published recording at `id` using any segment decoder closure
/// (`decode_segment`) and a meeting-mode `TextPipeline`.
///
/// Split from `Dictation` so unit tests can exercise the full stereo WAV ->
/// echo cancellation -> segment planning -> Clean Verbatim meeting pipeline ->
/// chronological utterance assembly -> `transcript.json` write path with a
/// deterministic decoder.
///
/// `goes_on` is asked before every segment and before the transcript is
/// written, so that a recording the person deletes meanwhile stays deleted.
pub fn transcribe_recording_with<F>(
    store: &MeetingStore,
    id: &str,
    pipeline: &TextPipeline,
    goes_on: impl Fn() -> bool,
    has_speech: impl Fn(usize, &[f32]) -> bool,
    mut decode_segment: F,
) -> Result<TranscriptionOutcome, String>
where
    F: FnMut(MeetingChannel, &[f32]) -> Result<Recognized, String>,
{
    let stopped = || Err("the transcription was stopped".to_string());
    let audio_path = store
        .audio_path(id)
        .ok_or_else(|| "recording audio.wav is missing".to_string())?;
    let (mic_raw, sys_raw, sample_rate) =
        read_stereo_wav(&audio_path).map_err(|e| e.to_string())?;

    let mic_frames = mic_raw.len();
    let (mic_clean, echo_report) = remove_echo(mic_raw, &sys_raw);

    let mut segments: Vec<MeetingSegmentRef> = Vec::new();
    segments.extend(plan_channel_segments(
        MeetingChannel::Microphone,
        &mic_clean,
        sample_rate,
    ));
    segments.extend(plan_channel_segments(
        MeetingChannel::System,
        &sys_raw,
        sample_rate,
    ));

    // Chronological order across both sides; on ties, microphone first.
    segments.sort_by_key(|seg| (seg.start_frame, seg.channel));

    let mut transcript = MeetingTranscript::default();
    let mut assembler = MeetingUtteranceAssembler::default();
    let mut any_failed = false;
    // Neighbours on the same channel. The other channel can be a different speaker.
    let mut previous = HashMap::new();

    for seg in segments {
        let source = match seg.channel {
            MeetingChannel::Microphone => &mic_clean,
            MeetingChannel::System => &sys_raw,
        };
        let end = seg.end_frame().min(source.len());
        if seg.start_frame >= end {
            continue;
        }
        if !goes_on() {
            return stopped();
        }
        let slice = &source[seg.start_frame..end];
        let start_secs = seg.start_frame as f64 / f64::from(sample_rate);
        let end_secs = end as f64 / f64::from(sample_rate);

        let result = read_piece(slice, previous.remove(&seg.channel), &has_speech, |audio| {
            decode_segment(seg.channel, audio)
        });
        let decoded = match result {
            Ok(heard) if !heard.truncated => {
                let cleaned = pipeline.process(&heard.text).text;
                if !heard.used_speaker_conditioning {
                    previous.insert(seg.channel, (slice, heard.text));
                }
                DecodedSegment {
                    channel: seg.channel,
                    start: start_secs,
                    end: end_secs,
                    text: cleaned,
                    is_failed: false,
                }
            }
            _ => {
                any_failed = true;
                DecodedSegment {
                    channel: seg.channel,
                    start: start_secs,
                    end: end_secs,
                    text: String::new(),
                    is_failed: true,
                }
            }
        };

        let prev = transcript
            .decoded_frames
            .get(&seg.channel)
            .copied()
            .unwrap_or(0);
        transcript.decoded_frames.insert(seg.channel, prev.max(end));
        transcript.utterances.extend(assembler.append(decoded));
    }
    transcript.utterances.extend(assembler.flush());

    // Record full frame coverage on channels that had only silence.
    transcript
        .decoded_frames
        .entry(MeetingChannel::Microphone)
        .or_insert(mic_frames);
    transcript
        .decoded_frames
        .entry(MeetingChannel::System)
        .or_insert(sys_raw.len());

    let state = if any_failed {
        MeetingTranscriptionState::Partial
    } else {
        MeetingTranscriptionState::Complete
    };

    if !goes_on() {
        return stopped();
    }
    store
        .write_transcript(id, &transcript, false)
        .map_err(|e| e.to_string())?;
    let is_there = store.change_metadata(id, |meta| meta.transcription_state = state);
    if state == MeetingTranscriptionState::Complete && is_there.unwrap_or(false) {
        store.mark_completed(id);
    }

    Ok(TranscriptionOutcome {
        transcript,
        state,
        echo_report,
    })
}

/// Build the Clean Verbatim pipeline configured for meetings: removes filler
/// words and stutters while keeping `"scratch that"` and short interjections.
pub fn meeting_pipeline(
    replacements: Vec<ramble_text::dictionary::DictionaryReplacement>,
) -> TextPipeline {
    let mut pipeline = TextPipeline::with_replacements(replacements);
    pipeline.spoken_corrections = false;
    pipeline.allow_press_return_command = false;
    pipeline.context.use_built_in_pack = true;
    pipeline
}

fn read_piece(
    samples: &[f32],
    previous: Option<(&[f32], String)>,
    has_speech: impl Fn(usize, &[f32]) -> bool,
    mut recognize: impl FnMut(&[f32]) -> Result<Recognized, String>,
) -> Result<Recognized, String> {
    let first = recognize(samples)?;
    let Some((before, text)) = previous else {
        return Ok(first);
    };
    if !first.text.trim().is_empty() || first.used_speaker_conditioning {
        return Ok(first);
    }
    let both = [before, samples].concat();
    let pair = PieceRetry::new(&both, before.len(), super::format::MEETING_SAMPLE_RATE);
    let (cut, probe) = pair.probe();
    if !has_speech(cut, probe) {
        return Ok(first);
    }
    pair.read(&text, recognize)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::meetings::format::{
        new_uuid_v4, system_time_from_unix_secs, MeetingRecordingMetadata, SystemAudioSummary,
    };
    use crate::meetings::writer::MeetingWriter;

    #[test]
    fn blank_speech_in_a_meeting_uses_the_previous_voice_on_that_channel() {
        let mut calls = vec![];
        let first = vec![0.1; 228_000];
        let last = vec![0.2; 63_591];
        let heard = read_piece(
            &last,
            Some((first.as_slice(), "First.".into())),
            |cut, probe| cut == 32_000 && probe.len() == 95_591,
            |samples| {
                calls.push(samples.len());
                Ok(ramble_engine::Recognized {
                    text: if samples.len() == 291_591 {
                        "first and last".into()
                    } else {
                        String::new()
                    },
                    ..Default::default()
                })
            },
        )
        .unwrap();
        assert_eq!(heard.text, "and last");
        assert_eq!(calls, [63_591, 95_591, 291_591]);
    }

    #[test]
    fn meeting_transcription_runs_echo_removal_and_clean_verbatim_meeting_mode() {
        let dir = std::env::temp_dir().join(format!(
            "openramble-meeting-transcribe-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let store = MeetingStore::new(dir.clone());

        let id = new_uuid_v4();
        let meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary {
                was_requested: true,
                ever_delivered_buffers: true,
                ever_delivered_audio: true,
                output_transport: Some("wasapi-loopback".into()),
            },
        );
        store.write_metadata(&meta, true).unwrap();

        // 0..2s: user speaks ("microphone"), 2.5..4.5s: remote speaks ("system").
        let total = 80_000; // 5 s at 16 kHz
        let mut mic = vec![0.0_f32; total];
        let mut sys = vec![0.0_f32; total];
        for (i, sample) in mic.iter_mut().enumerate().take(32_000) {
            *sample = (i as f32 * 0.09).sin() * 0.35;
        }
        for (i, sample) in sys.iter_mut().enumerate().take(72_000).skip(40_000) {
            *sample = (i as f32 * 0.13).cos() * 0.25;
        }

        let mut writer = MeetingWriter::new(&store.incomplete_directory(&id));
        writer.open().unwrap();
        writer.append(&mic, &sys).unwrap();
        writer.finish().unwrap();
        store.publish(&id).unwrap();

        let pipeline = meeting_pipeline(ramble_text::starter::developer());
        let said = |channel: MeetingChannel, _: &[f32]| {
            Ok(Recognized {
                text: match channel {
                    MeetingChannel::Microphone => "Um, the deploy failed. Scratch that. It passed.",
                    MeetingChannel::System => "Uh, yeah.",
                }
                .into(),
                ..Default::default()
            })
        };
        let unused =
            |_: usize, _: &[f32]| -> bool { panic!("a piece with words needs no detector") };
        // Deleted or left meanwhile: nothing is written.
        assert!(transcribe_recording_with(&store, &id, &pipeline, || false, unused, said).is_err());
        assert!(store.transcript(&id).is_none());

        let outcome =
            transcribe_recording_with(&store, &id, &pipeline, || true, unused, said).unwrap();

        assert_eq!(outcome.state, MeetingTranscriptionState::Complete);
        assert_eq!(outcome.transcript.utterances.len(), 2);

        // Meeting mode removes fillers ("Um,") while preserving "Scratch that."!
        assert_eq!(
            outcome.transcript.utterances[0].channel,
            MeetingChannel::Microphone
        );
        assert_eq!(
            outcome.transcript.utterances[0].text,
            "The deploy failed. Scratch that. It passed."
        );
        assert_eq!(
            outcome.transcript.utterances[1].channel,
            MeetingChannel::System
        );
        assert_eq!(outcome.transcript.utterances[1].text, "Yeah.");

        let saved_meta = store.metadata(&id).unwrap();
        assert_eq!(
            saved_meta.transcription_state,
            MeetingTranscriptionState::Complete
        );
        let saved_tx = store.transcript(&id).unwrap();
        assert_eq!(saved_tx.utterances.len(), 2);

        // Deleted in the last moment before the words are written: they do not
        // bring its folder back.
        let asked = std::cell::Cell::new(0);
        let goes_on = || {
            asked.set(asked.get() + 1);
            if asked.get() == 3 {
                store.delete(&id).unwrap();
            }
            true
        };
        assert!(transcribe_recording_with(&store, &id, &pipeline, goes_on, unused, said).is_err());
        assert_eq!(asked.get(), 3, "once for each part, and once more");
        assert!(!store.directory(&id).exists());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
