//! Locked Ear reads only on the optional take. A successful blank answer
//! carries the owner's marks. A missing or late part carries no evidence.
use super::{models, Opened, SecondEars, LONGEST, RATE};
use crate::adapters::capture::Capture;
use crate::voice_lock::VoiceLockService;
use ramble_audio::resample::LiveResampler;
use ramble_core::voice_lock::VoiceLockProfile;
use ramble_engine::{SecondReader, SecondWatch, SpeakerFddt};
use ramble_text::leading_ear::{self, HeardWord};
use ramble_text::leading_parts::{Part, OVERLAP, STEP};
use ramble_text::second_ear::Language;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};
use std::time::{Duration, Instant};

const CUT: usize = 12 * RATE;
const REACH: usize = 4 * RATE;

pub(in crate::dictation) struct Leading {
    key_up: Arc<AtomicBool>,
    watch: Arc<SecondWatch>,
    request: mpsc::Sender<Rest>,
    parts: mpsc::Receiver<Read>,
    profile: VoiceLockProfile,
    generation: u64,
    model: models::Found,
}

struct Read {
    mixed: bool,
    part: Part,
    recorded: Vec<f32>,
}

struct Rest {
    frozen: Vec<f32>,
    end: Instant,
    alternative: Option<Mix>,
    first: Vec<HeardWord>,
}

pub(in crate::dictation) struct Mix {
    pub samples: Vec<f32>,
    pub marks: SpeakerFddt,
    pub owner: Vec<f32>,
    pub recovery: bool,
}

impl Drop for Leading {
    fn drop(&mut self) {
        self.signal_key_up();
        self.watch.cancel();
    }
}

impl Leading {
    pub(in crate::dictation) fn signal_key_up(&self) {
        self.key_up.store(true, Ordering::Relaxed);
    }

    pub(in crate::dictation) fn current(&self, lock: &VoiceLockService, uid: Option<&str>) -> bool {
        lock.is_on()
            && lock.reset_generation() == self.generation
            && lock.known_voice(uid).is_some_and(|p| {
                p.embedding == self.profile.embedding
                    && p.enrolled_device_uid == self.profile.enrolled_device_uid
            })
            && self.model.current()
    }

    pub(in crate::dictation) fn finish(
        &self,
        samples: &[f32],
        first: &[HeardWord],
        mix: Option<Mix>,
        end: Instant,
        released: Instant,
    ) -> Vec<Part> {
        self.signal_key_up();
        // A live part was heard on the recording. Only the verified mix of
        // this entire take can supply words when Voice heard none.
        let recovery = mix.as_ref().is_some_and(|m| m.recovery);
        let mut parts = Vec::new();
        for read in self.parts.try_iter() {
            if !accept(&mut parts, read, samples, recovery) {
                return vec![];
            }
        }
        let end = if parts.is_empty() {
            end
        } else {
            if parts.iter().all(|p| leading_ear::is_quiet(&p.lock)) {
                return parts;
            }
            end.min(released + Duration::from_millis(360))
                .min(Instant::now() + Duration::from_millis(500))
        };
        if Instant::now() >= end || (samples.len() > LONGEST && parts.is_empty()) {
            return parts;
        }
        self.watch.finish_by(end);
        if self
            .request
            .send(Rest {
                frozen: samples.to_vec(),
                end,
                alternative: mix,
                first: first.to_vec(),
            })
            .is_err()
        {
            return parts;
        }
        while let Ok(read) = self
            .parts
            .recv_timeout(end.saturating_duration_since(Instant::now()))
        {
            if Instant::now() >= end {
                break;
            }
            if !accept(&mut parts, read, samples, recovery) {
                return vec![];
            }
        }
        parts
    }
}

fn accept(parts: &mut Vec<Part>, read: Read, frozen: &[f32], recovery: bool) -> bool {
    if recovery && (!read.mixed || read.part.range != (0..frozen.len())) {
        return true;
    }
    let end = read.part.range.end;
    let Some(begin) = end.checked_sub(read.recorded.len()) else {
        return false;
    };
    if frozen.get(begin..end) != Some(&read.recorded) {
        return false;
    }
    parts.push(read.part);
    true
}

fn valley(sound: &[f32]) -> usize {
    let low = CUT - REACH;
    let frames = sound[low..CUT].chunks_exact(320);
    let mut best = (f64::INFINITY, CUT);
    for (i, frame) in frames.enumerate() {
        let energy = frame.iter().map(|v| f64::from(*v).powi(2)).sum::<f64>();
        if energy <= best.0 {
            best = (energy, low + i * 320 + 160)
        }
    }
    best.1
}

impl SecondEars {
    pub(super) fn follow_leading(
        &self,
        root: &Path,
        capture: &Capture,
        lock: &Arc<VoiceLockService>,
        live: bool,
    ) -> Option<Leading> {
        let model = models::find(root, Language::Russian)?;
        if !model.has_lesson() || !lock.requires_match() {
            return None;
        }
        let uid = capture.device_uid().map(str::to_owned);
        let profile = lock.known_voice(uid.as_deref())?;
        if profile.enrolled_device_uid != uid {
            return None;
        }
        let generation = lock.reset_generation();
        let mut state = self.slot.try_lock().ok()?;
        if state.current.upgrade().is_some() {
            return None;
        }
        let watch = Arc::new(SecondWatch::default());
        let key_up = Arc::new(AtomicBool::new(false));
        let (request, receive) = mpsc::channel::<Rest>();
        let (send, parts) = mpsc::channel::<Read>();
        state.current = Arc::downgrade(&watch);
        let mut cache = state.cached.take();
        state.retiring = false;
        drop(state);
        let handle = Leading {
            watch: watch.clone(),
            key_up: key_up.clone(),
            request,
            parts,
            profile,
            generation,
            model: model.clone(),
        };
        let slot = self.slot.clone();
        let rate = capture.sample_rate();
        let mut follow = capture.follow();
        let lock = lock.clone();
        std::thread::Builder::new()
            .name("openramble-locked-ear".into())
            .spawn(move || {
                let mut work = || -> Option<()> {
                    let reader = Opened::get(&mut cache, &model, &watch)?;
                    if !reader.ear_has_lock() {
                        return None;
                    }
                    let mut converter = LiveResampler::new(rate).ok()?;
                    let mut buffer = Vec::new();
                    let mut start = 0;
                    let mut before = 0;
                    let mut answer = |raw: &[f32],
                                      start: usize,
                                      before: usize,
                                      first: &[HeardWord],
                                      mix: Option<Mix>,
                                      stop: &AtomicBool| {
                        if watch.stopped() || stop.load(Ordering::Relaxed) || !model.current() {
                            return None;
                        }
                        let plain = lock.build_fddt_with_whole(raw, uid.as_deref(), Some(stop))?;
                        if stop.load(Ordering::Relaxed) || watch.stopped() {
                            return None;
                        }
                        let marks = SpeakerFddt {
                            features: plain.fddt,
                            steps: plain.steps,
                        };
                        let mix_only = mix.as_ref().is_some_and(|m| m.recovery);
                        let mut pieces = None;
                        if let Some(other) = mix.filter(|m| {
                            start == 0
                                && m.samples.len() == raw.len()
                                && m.owner == plain.owner_embedding
                        }) {
                            pieces = read(
                                reader,
                                &other.samples,
                                first,
                                0,
                                &other.owner,
                                &other.marks,
                                &watch,
                            )
                            .filter(|v| {
                                v.iter().flatten().any(|w| {
                                    w.text
                                        .chars()
                                        .any(|c| ('А'..='я').contains(&c) || matches!(c, 'Ё' | 'ё'))
                                })
                            });
                        }
                        if mix_only && pieces.is_none() {
                            return None;
                        }
                        let mixed = pieces.is_some();
                        let pieces = pieces.or_else(|| {
                            read(
                                reader,
                                raw,
                                first,
                                start - before,
                                &plain.owner_embedding,
                                &marks,
                                &watch,
                            )
                        })?;
                        let part = Part {
                            range: start..start + raw.len() - before,
                            pieces: pieces
                                .into_iter()
                                .map(|mut piece| {
                                    for word in &mut piece {
                                        word.start -= before as f64 / RATE as f64;
                                        word.end -= before as f64 / RATE as f64;
                                    }
                                    piece
                                })
                                .collect(),
                            lock: marks.features.get(before / STEP * 4..)?.to_vec(),
                        };
                        if watch.stopped() || part.lock.is_empty() {
                            return None;
                        }
                        send.send(Read {
                            mixed,
                            part,
                            recorded: raw.to_vec(),
                        })
                        .ok()
                    };
                    loop {
                        if watch.stopped() {
                            return None;
                        }
                        match receive.recv_timeout(Duration::from_millis(50)) {
                            Ok(mut rest) => {
                                if rest.alternative.as_ref().is_some_and(|m| m.recovery) {
                                    start = 0;
                                    before = 0;
                                    rest.first.clear();
                                }
                                let count = rest.frozen.len().checked_sub(start)?;
                                if count == 0
                                    || count > LONGEST
                                    || (start > 0 && count + before < 2 * RATE)
                                {
                                    return None;
                                }
                                let abort = super::super::cleaner::deadline_abort(rest.end);
                                return answer(
                                    &rest.frozen[start - before..],
                                    start,
                                    before,
                                    &rest.first,
                                    rest.alternative,
                                    &abort.flag,
                                );
                            }
                            Err(mpsc::RecvTimeoutError::Disconnected) => return None,
                            Err(mpsc::RecvTimeoutError::Timeout) => {}
                        }
                        if !live || key_up.load(Ordering::Relaxed) {
                            continue;
                        }
                        buffer.extend(converter.push(&follow()).ok()?);
                        if buffer.len() >= before + CUT {
                            let cut = valley(&buffer[before..]);
                            if answer(&buffer[..before + cut], start, before, &[], None, &key_up)
                                .is_some()
                            {
                                buffer.drain(..before + cut - OVERLAP);
                                start += cut;
                                before = OVERLAP;
                            } else if !key_up.load(Ordering::Relaxed) {
                                return None;
                            }
                        }
                    }
                };
                let _ = work();
                if let Ok(mut state) = slot.lock() {
                    if !state.retiring {
                        state.cached = cache
                    }
                }
            })
            .ok()?;
        Some(handle)
    }
}

fn read(
    reader: &mut SecondReader,
    samples: &[f32],
    first: &[HeardWord],
    offset: usize,
    owner: &[f32],
    marks: &SpeakerFddt,
    watch: &SecondWatch,
) -> Option<Vec<Vec<HeardWord>>> {
    let duration = samples.len() as f64 / RATE as f64;
    let from = offset as f64 / RATE as f64;
    let local = first
        .iter()
        .filter(|w| {
            let t = (w.start + w.end) / 2.;
            t >= from && t < from + duration
        })
        .map(|w| HeardWord {
            start: w.start - from,
            end: w.end - from,
            ..w.clone()
        })
        .collect::<Vec<_>>();
    let mut pieces = Vec::new();
    for (lo, hi) in leading_ear::pieces_up_to(&local, duration, 30.) {
        let range = ramble_text::leading_english::place(lo..hi, samples.len());
        let slice = marks.slice(range.start, range.end);
        let words = reader
            .read_locked_ear(&samples[range], owner, &slice.features, watch)
            .ok()?;
        pieces.push(
            words
                .into_iter()
                .map(|w| HeardWord {
                    text: w.text,
                    start: lo + f64::from(w.start),
                    end: lo + f64::from(w.end),
                    certainty: Some(f64::from(w.certainty)),
                })
                .collect(),
        );
    }
    Some(pieces)
}

/// Keep the first reader's commands, paragraph choices and taught spellings.
/// A completed decision to withhold all words is distinct from no answer.
pub(in crate::dictation) fn write(
    parts: &[Part],
    first: &[HeardWord],
    text: &str,
    pipeline: &ramble_text::TextPipeline,
    empty: bool,
) -> Option<(String, Vec<ramble_text::TimedWordSpan>)> {
    use ramble_text::{leading_english, paragraphs, TimedWordSpan};
    let only = parts.first()?;
    let timed = |words: &[HeardWord]| {
        words
            .iter()
            .map(|w| TimedWordSpan {
                text: w.text.clone(),
                start_ms: (w.start * 1000.).round() as i64,
                end_ms: (w.end * 1000.).round() as i64,
            })
            .collect::<Vec<_>>()
    };
    let raw = paragraphs::mark(text, &timed(first));
    let original = pipeline.run(&raw);
    let (text, words) = if empty {
        if parts.len() != 1 || only.range.start != 0 {
            return None;
        }
        let words = leading_ear::prepared(&only.pieces, &[], &Default::default());
        let text = words
            .iter()
            .map(|w| w.text.as_str())
            .collect::<Vec<_>>()
            .join(" ");
        if super::desktop_language(&text) != Some(Language::Russian)
            || leading_english::runaway(&text, only.range.len())
            || leading_english::loops(&text)
        {
            return None;
        }
        (text, words)
    } else {
        let keeping = leading_english::keeping_word_indices(
            &raw,
            first,
            &original.provenance.after_dictionary,
            &pipeline.replacements,
        )?;
        let out = ramble_text::leading_parts::write(parts, first, &keeping)?;
        if out.words.is_empty() {
            return Some((String::new(), Vec::new()));
        }
        if leading_english::loops(&out.text) {
            return None;
        }
        (out.text, out.words)
    };
    let spans = timed(&words);
    let marked = paragraphs::mark(&text, &spans);
    let second = pipeline.run_with_acoustic(&marked, &spans, None);
    let flat = |s: &str| pipeline.run(&s.replace(ramble_text::pipeline::PARAGRAPH_MARK, " "));
    if empty {
        if second.output.command != original.output.command
            || !leading_english::cleaned_has_content(&second, &text)
        {
            return None;
        }
    } else if !leading_english::may_lead(&raw, &original, &second, &flat(&raw), &flat(&marked)) {
        return None;
    }
    Some((text, spans))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_matching_complete_parts_survive_a_timeout() {
        let read = |x| Read {
            mixed: false,
            part: Part {
                range: 0..2,
                pieces: vec![],
                lock: vec![0.; 4],
            },
            recorded: vec![0., x],
        };
        let mut parts = vec![];
        assert!(!accept(&mut parts, read(1.), &[0., 0., 1.], false));
        assert!(!accept(&mut parts, read(1.), &[0.], false));
        assert!(accept(&mut parts, read(1.), &[0., 1., 0.], false));
        assert_eq!(parts.len(), 1);
    }
    #[test]
    fn empty_recovery_needs_the_whole_mix_even_after_a_live_cut() {
        let frozen = [0., 1., 2.];
        let read = |mixed, end| Read {
            mixed,
            part: Part {
                range: 0..end,
                pieces: vec![],
                lock: vec![0.; 4],
            },
            recorded: frozen[..end].to_vec(),
        };
        let mut parts = vec![];
        for (mixed, end) in [(false, 2), (false, 3), (true, 2)] {
            assert!(accept(&mut parts, read(mixed, end), &frozen, true));
            assert!(parts.is_empty(), "mixed={mixed}, end={end}");
        }
        assert!(accept(&mut parts, read(true, 3), &frozen, true));
        assert_eq!(parts.len(), 1);
    }

    #[test]
    fn a_cleaner_cannot_recover_an_empty_take_in_the_wrong_language() {
        let part = |text: &str| Part {
            range: 0..16000,
            pieces: vec![vec![HeardWord {
                text: text.into(),
                start: 0.,
                end: 0.6,
                certainty: Some(0.99),
            }]],
            lock: [0.6, 0.5, -1., 1.].repeat(12),
        };
        let pipeline = ramble_text::TextPipeline::default();
        assert!(write(&[part("hello")], &[], "", &pipeline, true).is_none());
        assert!(write(&[part("...")], &[], "", &pipeline, true).is_none());
        assert!(write(&[part("привет")], &[], "", &pipeline, true).is_some());
    }

    #[test]
    fn looping_and_runaway_russian_helper_output_is_rejected() {
        let pipeline = ramble_text::TextPipeline::default();
        let make_words = |tokens: &[&str], step: f64| -> Vec<HeardWord> {
            tokens
                .iter()
                .enumerate()
                .map(|(i, text)| HeardWord {
                    text: (*text).into(),
                    start: i as f64 * step,
                    end: (i as f64 + 0.8) * step,
                    certainty: Some(0.95),
                })
                .collect()
        };

        // 1. Empty-take recovery: a 4-word phrase repeated 5 times in 5 seconds (4 words/sec).
        let circle: Vec<&str> = ["мы", "должны", "отправить", "документ"]
            .into_iter()
            .cycle()
            .take(20)
            .collect();
        let looping_empty = Part {
            range: 0..(5 * 16_000),
            pieces: vec![make_words(&circle, 0.25)],
            lock: [0.6, 0.5, -1., 1.].repeat(62),
        };
        assert!(
            write(&[looping_empty], &[], "", &pipeline, true).is_none(),
            "looping helper output must not fill an empty Russian take"
        );

        // 2. Empty-take recovery: runaway word rate (> 8 words/sec, 12 words in 1 second).
        let fast = [
            "один",
            "два",
            "три",
            "четыре",
            "пять",
            "шесть",
            "семь",
            "восемь",
            "девять",
            "десять",
            "одиннадцать",
            "двенадцать",
        ];
        let runaway_empty = Part {
            range: 0..16_000,
            pieces: vec![make_words(&fast, 0.08)],
            lock: [0.6, 0.5, -1., 1.].repeat(12),
        };
        assert!(
            write(&[runaway_empty], &[], "", &pipeline, true).is_none(),
            "runaway helper output must not fill an empty Russian take"
        );

        // 3. Non-empty take: Voice heard 5 real words; Locked Ear repeats them 5 times.
        let first_tokens = ["мы", "должны", "отправить", "этот", "документ"];
        let first = make_words(&first_tokens, 0.8);
        let first_text = first_tokens.join(" ");
        let looped_tokens: Vec<&str> = first_tokens.into_iter().cycle().take(25).collect();
        let looping_led = Part {
            range: 0..(5 * 16_000),
            pieces: vec![make_words(&looped_tokens, 0.2)],
            lock: [0.6, 0.5, -1., 1.].repeat(62),
        };
        assert!(
            write(&[looping_led], &first, &first_text, &pipeline, false).is_none(),
            "looping helper output must not replace a non-empty Russian dictation"
        );
    }
}
