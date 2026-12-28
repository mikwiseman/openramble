//! The thinking pauses of one recording, for Kotlin: which stretches are to be
//! heard again (`ramble_text::thinking_pauses`), one after the other. What is
//! called off stays until it has been heard.

use std::collections::VecDeque;
use std::sync::Mutex;

use jni::objects::{JClass, JFloatArray, JString};
use jni::sys::{jboolean, jfloatArray, jint, jlong, jstring, JNI_FALSE};
use jni::JNIEnv;
use ramble_audio::pauses::Envelope;
use ramble_audio::quiet::quiet_dictation_gain;
use ramble_core::segmenter::DEFAULT_SPEECH_PEAK;
use ramble_text::thinking_pauses::{Listen, Pauses, Sound};
use ramble_text::TimedWordSpan;
use serde::Serialize;

use crate::{to_jstring, TimedWordDto};

#[derive(Default)]
struct Listening {
    pauses: Pauses,
    waiting: VecDeque<Listen>,
}

#[derive(Serialize)]
struct Settled {
    text: String,
    words: Vec<TimedWordDto>,
}

impl Listening {
    fn hear(&mut self, words: &[TimedWordSpan], samples: &[f32], base: usize, is_kept: bool) {
        let mut loudness = Envelope::default();
        samples.iter().for_each(|sample| loudness.push(*sample));
        let sound = Sound {
            samples,
            rate: 16_000,
            // A quiet voice is raised for the engine, and here it counts for more.
            peak: DEFAULT_SPEECH_PEAK / quiet_dictation_gain(loudness),
        };
        let new = self.pauses.in_piece(words, sound, base, is_kept);
        // The same pause again, with more of what was said after it.
        self.waiting
            .retain(|old| !new.iter().any(|new| new.covers(old)));
        self.waiting.extend(new);
    }

    fn next(&mut self) -> Option<&[f32]> {
        let next = self.waiting.front()?;
        self.pauses.begin();
        Some(&next.samples)
    }

    /// `words` is what the engine wrote for `next`, or nothing if it failed.
    fn heard(&mut self, words: Option<&[TimedWordSpan]>) {
        if let (Some(listen), Some(words)) = (self.waiting.pop_front(), words) {
            self.pauses.keep(&listen, words);
        }
    }
}

fn spans(json: &str) -> Option<Vec<TimedWordSpan>> {
    let words: Vec<TimedWordDto> = serde_json::from_str(json).ok()?;
    let span = |word: TimedWordDto| TimedWordSpan {
        text: word.text,
        start_ms: word.t0_ms,
        end_ms: word.t1_ms,
    };
    Some(words.into_iter().map(span).collect())
}

/// Runs `work` on the listening behind `handle`, unless that is over.
fn with<T>(handle: jlong, work: impl FnOnce(&mut Listening) -> Option<T>) -> Option<T> {
    let listening = unsafe { (handle as *const Mutex<Listening>).as_ref() }?;
    work(&mut listening.lock().unwrap_or_else(|e| e.into_inner()))
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativePausesCreate(
    _env: JNIEnv,
    _class: JClass,
) -> jlong {
    Box::into_raw(Box::new(Mutex::new(Listening::default()))) as jlong
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativePausesHear(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    words_json: JString,
    samples: JFloatArray,
    base: jint,
    is_kept: jboolean,
) {
    let Ok(json) = env.get_string(&words_json).map(String::from) else {
        return;
    };
    let total = env.get_array_length(&samples).unwrap_or(0).max(0) as usize;
    let mut sound = vec![0.0f32; total];
    if env.get_float_array_region(&samples, 0, &mut sound).is_err() {
        return;
    }
    if let Some(words) = spans(&json) {
        with(handle, |listening| {
            listening.hear(&words, &sound, base.max(0) as usize, is_kept != JNI_FALSE);
            Some(())
        });
    }
}

/// The stretch that is to be heard next, or null.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativePausesNext(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
) -> jfloatArray {
    let samples = with(handle, |listening| listening.next().map(<[f32]>::to_vec));
    let array = samples.and_then(|samples| {
        let array = env.new_float_array(samples.len() as jint).ok()?;
        env.set_float_array_region(&array, 0, &samples).ok()?;
        Some(array.into_raw())
    });
    array.unwrap_or(std::ptr::null_mut())
}

/// `words_json` is null when the engine failed.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativePausesHeard(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    words_json: JString,
) {
    let words = if words_json.is_null() {
        None
    } else {
        let json = env.get_string(&words_json).map(String::from).ok();
        json.and_then(|json| spans(&json))
    };
    with(handle, |listening| {
        listening.heard(words.as_deref());
        Some(())
    });
}

/// The text and the words without the wrong stops, or null when nothing changes.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativePausesSettled(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    text: JString,
    words_json: JString,
) -> jstring {
    let text = env.get_string(&text).map(String::from).ok();
    let json = env.get_string(&words_json).map(String::from).ok();
    let settled = text.zip(json).and_then(|(text, json)| {
        let words = spans(&json)?;
        with(handle, |listening| listening.pauses.settled(&text, &words))
    });
    let answer = settled.and_then(|(text, words)| {
        let word = |word: TimedWordSpan| TimedWordDto {
            text: word.text,
            t0_ms: word.start_ms,
            t1_ms: word.end_ms,
        };
        let words = words.into_iter().map(word).collect();
        serde_json::to_string(&Settled { text, words }).ok()
    });
    answer.map_or(std::ptr::null_mut(), |json| to_jstring(&mut env, &json))
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativePausesClose(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle != 0 {
        let _ = unsafe { Box::from_raw(handle as *mut Mutex<Listening>) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(list: &[(&str, i64)]) -> Vec<TimedWordSpan> {
        list.iter()
            .map(|&(text, start_ms)| TimedWordSpan {
                text: text.to_string(),
                start_ms,
                end_ms: start_ms + 300,
            })
            .collect()
    }

    /// Two seconds of speech, two of quiet, and `seconds` of speech.
    fn sound(seconds: usize) -> Vec<f32> {
        let speech = |seconds: usize| -> Vec<f32> {
            (0..seconds * 16_000)
                .map(|at| 0.3 * (at as f32 * 0.16).sin())
                .collect()
        };
        [speech(2), vec![0.0; 32_000], speech(seconds)].concat()
    }

    fn broken_in_two() -> Vec<TimedWordSpan> {
        words(&[
            ("Мы", 100),
            ("хотели.", 1_400),
            ("Поехать", 4_100),
            ("туда.", 5_400),
        ])
    }

    #[test]
    fn a_stop_that_the_second_listen_does_not_write_goes() {
        let mut listening = Listening::default();
        listening.hear(&broken_in_two(), &sound(2), 0, false);
        assert_eq!(listening.next().unwrap().len(), 72_000);
        listening.heard(Some(&words(&[
            ("хотели", 1_400),
            ("поехать", 2_600),
            ("туда.", 3_900),
        ])));
        assert!(listening.next().is_none());
        let settled = listening
            .pauses
            .settled("Мы хотели. Поехать туда.", &broken_in_two());
        assert_eq!(settled.unwrap().0, "Мы хотели поехать туда.");
    }

    #[test]
    fn a_quiet_voice_has_its_pauses_too() {
        let quiet: Vec<f32> = sound(2).iter().map(|sample| sample * 0.03).collect();
        let mut listening = Listening::default();
        listening.hear(&broken_in_two(), &quiet, 0, false);
        let next = listening.next().expect("0.009 is a voice in a silent room");
        assert_eq!(next.len(), 72_000);
        assert!(next.iter().all(|sample| *sample < 0.01), "as it was heard");
    }

    #[test]
    fn what_was_called_off_waits_and_what_failed_does_not() {
        let mut listening = Listening::default();
        listening.hear(&broken_in_two(), &sound(2), 0, false);
        assert!(listening.next().is_some());
        assert!(listening.next().is_some(), "nobody has heard it yet");
        listening.heard(None);
        assert!(listening.next().is_none());
    }

    #[test]
    fn a_pause_waits_only_once_and_with_the_most_of_what_followed() {
        let mut listening = Listening::default();
        listening.hear(&broken_in_two(), &sound(2), 0, false);
        listening.hear(&broken_in_two(), &sound(4), 0, false);
        assert_eq!(listening.waiting.len(), 1);
        assert!(listening.next().unwrap().len() > 72_000);
    }
}
